// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import Storage
import SwiftData
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Files domain entry point.
public enum FilesFeature {
    /// Sub-tab shown by the Files console.
    public enum Mode: String, CaseIterable, Identifiable {
        case workspace, transfer, httpsInstaller, storage

        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .workspace: "Workspace"
            case .transfer: "Wi-Fi Transfer"
            case .httpsInstaller: "HTTPS Installer"
            case .storage: "Storage"
            }
        }
        public var symbol: String {
            switch self {
            case .workspace: "folder"
            case .transfer: "wifi.router"
            case .httpsInstaller: "lock.desktopcomputer"
            case .storage: "internaldrive"
            }
        }
    }
}

/// Local network transfer, TLS-bound installation, and cache maintenance console.
struct FilesView: View {
    let container: AppContainer
    let initialWorkspaceFolder: LibraryFileFolder

    @Query(sort: \StoredLibraryApp.addedAt, order: .reverse) var libraryApps: [StoredLibraryApp]
    @State var section: FilesFeature.Mode = .transfer
    @State var isServerRunning = false
    @State var serverURL: URL?
    @AppStorage("transferBasicAuthEnabled") var requiresPassword = false
    @AppStorage("transferUploadDestination") var transferUploadDestinationRawValue = "library"
    @State var transferUsername = ""
    @State var transferPassword = ""
    @State var tlsIdentityData: Data?
    @State var tlsIdentityPassword = ""
    @State var tlsImportGeneration = UUID()
    @State var advertisedTLSHost = LoopbackHTTPSHost.localHost
    @State var localTrustProfileURL: URL?
    @State var localRootCertificateURL: URL?
    @State var localHTTPSInstaller: LocalHTTPSInstaller?
    @State var localInstallationSession: LocalInstallationSession?
    @State var localInstallationState: LocalInstallationState = .idle
    @State var localStateTask: Task<Void, Never>?
    @State var selectedInstallAppID: UUID?
    @AppStorage("preferredTransportEngine") var preferredTransportEngine = "automatic"
    @AppStorage("externalManifestURL") var externalManifestURLText = ""
    @State var showingTLSImporter = false
    @State var cacheMetrics = StorageMetrics(cachedFileCount: 0, cacheBytes: 0)
    @State var isWorking = false
    @State var statusMessage: String?
    @State var showingDiagnosticLog = false
    @State var diagnosticEventID: UUID?

    init(
        container: AppContainer,
        initialMode: FilesFeature.Mode = .transfer,
        initialWorkspaceFolder: LibraryFileFolder = .inbox
    ) {
        self.container = container
        self.initialWorkspaceFolder = initialWorkspaceFolder
        _section = State(initialValue: initialMode)
    }

    var hasActiveInstallationSession: Bool {
        localHTTPSInstaller != nil || localInstallationSession != nil
    }

    var transferUploadDestination: TransferUploadDestination {
        TransferUploadDestination(rawValue: transferUploadDestinationRawValue) ?? .library
    }

    /// iOS 18+ requires Apple-provisioned local-install entitlements that this target does not include.
    var localInstallEntitlementsAvailable: Bool {
        guard #available(iOS 18.0, *) else { return true }
        return Bundle.main.object(forInfoDictionaryKey: "KagiStoreLocalInstallEntitlementsAvailable") as? Bool ?? false
    }

    private var hasSignedInstallerArchive: Bool {
        libraryApps.contains { app in
            app.originKind == "signed"
                && app.resolvedArchiveURL.map { FileManager.default.fileExists(atPath: $0.path) } == true
        }
    }

    var isUsingExternalManifest: Bool {
        switch preferredTransportEngine {
        case "externalManifest": true
        case "automatic":
            !(hasSignedInstallerArchive && localInstallEntitlementsAvailable)
                && Self.isValidHTTPSManifest(externalManifestURLText)
        default: false
        }
    }

    var externalManifestEnabledBinding: Binding<Bool> {
        Binding(
            get: { isUsingExternalManifest },
            set: { isEnabled in
                preferredTransportEngine = isEnabled ? "externalManifest" : "localServer"
            }
        )
    }

    private static func isValidHTTPSManifest(_ value: String) -> Bool {
        guard let components = URLComponents(string: value.trimmingCharacters(in: .whitespacesAndNewlines)),
              components.scheme?.lowercased() == "https",
              components.host?.isEmpty == false,
              components.user == nil,
              components.password == nil,
              components.fragment == nil else {
            return false
        }
        return true
    }

    var body: some View {
        List {
            Section {
                Picker("Files mode", selection: $section) {
                    ForEach(FilesFeature.Mode.allCases) { item in
                        Label(item.title, systemImage: item.symbol).tag(item)
                    }
                }
                .pickerStyle(.segmented)
            }
            switch section {
            case .workspace: workspaceSection
            case .transfer: transferSection
            case .httpsInstaller: httpsInstallerSection
            case .storage: storageSection
            }
        }
        .navigationTitle("Files")
        .task {
            refreshStorageMetrics()
            if let address = await container.transferHubServer.currentAddress(), let url = address.url {
                transferUploadDestinationRawValue = (await container.transferHubServer.currentDestination()).rawValue
                serverURL = url
                isServerRunning = true
                requiresPassword = await container.transferHubServer.requiresAuthentication()
            }
        }
        .onChange(of: requiresPassword) { _, enabled in
            Task { await updateCredentials(isEnabled: enabled) }
        }
        .fileImporter(
            isPresented: $showingTLSImporter,
            allowedContentTypes: [
                UTType(filenameExtension: "p12") ?? .data,
                .item,
                .archive,
                .zip,
                .data
            ],
            allowsMultipleSelection: false,
            onCompletion: importTLSIdentity
        )
        .onDisappear {
            localStateTask?.cancel()
            localStateTask = nil
            if let installer = localHTTPSInstaller {
                Task { await installer.stop() }
            }
            localHTTPSInstaller = nil
            localInstallationSession = nil
            localInstallationState = .stopped
            tlsIdentityData = nil
            tlsIdentityPassword = ""
            tlsImportGeneration = UUID()
        }
        .alert("Files", isPresented: Binding(
            get: { statusMessage != nil },
            set: { if !$0 { statusMessage = nil } }
        )) {
            Button("View Diagnostic Log") { showingDiagnosticLog = true }
            Button("OK", role: .cancel) { statusMessage = nil }
        } message: {
            Text(statusMessage ?? "")
        }
        .sheet(isPresented: $showingDiagnosticLog) {
            ActivityLogsView(logger: container.diagnostics, initialEventID: diagnosticEventID) {
                showingDiagnosticLog = false
            }
        }
    }

    private var workspaceSection: some View {
        Section {
            NavigationLink {
                LibraryFilesBrowserView(
                    container: container,
                    searchText: "",
                    initialFolder: initialWorkspaceFolder
                )
            } label: {
                Label("Browse app files and folders", systemImage: "folder.badge.gearshape")
            }
            Text("Downloads, archives, signing assets, backups, pairing files, and selected folders.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } header: {
            Text("Workspace Browser")
        }
    }

    private var transferSection: some View {
        Section {
            Picker("Save uploads to", selection: $transferUploadDestinationRawValue) {
                ForEach(TransferUploadDestination.allCases) { destination in
                    Text(destination.title).tag(destination.rawValue)
                }
            }
            .disabled(isServerRunning || isWorking)
            Text(transferUploadDestination.detail)
                .font(.footnote)
                .foregroundStyle(.secondary)
            LabeledContent("Status", value: isServerRunning ? "Active" : "Stopped")
            if let serverURL {
                HStack {
                    Text(serverURL.absoluteString)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .lineLimit(2)
                    Spacer(minLength: 8)
                    Button {
                        UIPasteboard.general.string = serverURL.absoluteString
                        statusMessage = "Transfer address copied."
                    } label: {
                        Image(systemName: "doc.on.doc")
                    }
                    .accessibilityLabel("Copy transfer address")
                }
                ShareLink(item: serverURL) {
                    Label("Share upload address", systemImage: "square.and.arrow.up")
                }
                TransferQRCodeView(url: serverURL)
            }
            Toggle("Require a password", isOn: $requiresPassword)
                .disabled(isServerRunning)
            if requiresPassword {
                TextField("Username", text: $transferUsername)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .disabled(isServerRunning)
                SecureField("Password", text: $transferPassword)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .disabled(isServerRunning)
                if !isServerRunning && (transferUsername.isEmpty || transferPassword.isEmpty) {
                    Text("Enter a username and password before starting the server.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            Button(isServerRunning ? "Stop Transfer Server" : "Start Transfer Server") {
                Task { await toggleTransferServer() }
            }
            .disabled(
                isWorking
                    || (!isServerRunning && requiresPassword && (transferUsername.isEmpty || transferPassword.isEmpty))
            )
            if isServerRunning {
                if requiresPassword {
                    Text("Basic Authentication protects all routes; HTTP still sends credentials and files unencrypted.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    Label("Local-network warning: WebDAV has no password. Any device on this Wi-Fi network may read, upload, or delete files.", systemImage: "exclamationmark.shield.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            }
        } header: {
            Text("Wi-Fi Transfer")
        }
    }

    private var httpsInstallerSection: some View {
        HTTPSInstallerSectionView(
            libraryApps: libraryApps,
            selectedAppID: $selectedInstallAppID,
            hasImportedTLSIdentity: tlsIdentityData != nil,
            tlsIdentityPassword: $tlsIdentityPassword,
            advertisedHost: $advertisedTLSHost,
            trustProfileURL: localTrustProfileURL,
            rootCertificateURL: localRootCertificateURL,
            externalManifestEnabled: externalManifestEnabledBinding,
            externalManifestURLText: $externalManifestURLText,
            installationSession: localInstallationSession,
            installationState: localInstallationState,
            hasActiveSession: hasActiveInstallationSession,
            isWorking: isWorking,
            localInstallEntitlementsAvailable: localInstallEntitlementsAvailable,
            onImportIdentity: { showingTLSImporter = true },
            onExportTrustProfile: exportLocalTrustProfile,
            onExportRootCertificate: exportLocalRootCertificate,
            onStart: { Task { await startLocalHTTPSInstaller() } },
            onStop: { Task { await stopLocalHTTPSInstaller() } }
        )
    }

    @ViewBuilder
    private var storageSection: some View {
        Section {
            NavigationLink {
                TransferHistoryView(container: container)
            } label: {
                Label("Browse transferred files", systemImage: "tray.full")
            }
        } header: {
            Text("Received Files")
        }
        let archivedApps = libraryApps.filter { $0.deactivatedDataArchiveURL != nil }
        if !archivedApps.isEmpty {
            Section {
                ForEach(archivedApps) { app in
                    AppDataSnapshotVerificationRow(app: app)
                }
            } header: {
                Text("App data snapshots")
            }
        }
        Section {
            LabeledContent("Cached files", value: "\(cacheMetrics.cachedFileCount)")
            LabeledContent(
                "Cache size",
                value: ByteCountFormatter.string(fromByteCount: cacheMetrics.cacheBytes, countStyle: .file)
            )
            Button("Clear Temporary Cache", role: .destructive) {
                do {
                    try StorageCleaner.clearCache()
                    refreshStorageMetrics()
                    statusMessage = "Temporary cache cleared. Imported apps and signing files were not removed."
                } catch {
                    statusMessage = error.localizedDescription
                }
            }
            .disabled(cacheMetrics.cachedFileCount == 0)
            Button("Remove Aged Inspection Artifacts") {
                let report = WorkspaceCleaner().cleanInspectionArtifacts(in: container.importedArchivesDirectory)
                refreshStorageMetrics()
                let reclaimed = ByteCountFormatter.string(fromByteCount: report.reclaimedBytes, countStyle: .file)
                statusMessage = "Removed \(report.removedCount) aged artifacts (\(reclaimed))."
            }
        } header: {
            Text("Storage Cleaner")
        }
    }
}

private struct AppDataSnapshotVerificationRow: View {
    let app: StoredLibraryApp
    @State private var result: String?
    @State private var isVerifying = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(app.name).font(.subheadline.weight(.medium))
            if let url = LibraryArchiveURLResolver.resolve(app.deactivatedDataArchiveURL),
               let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                LabeledContent("Archive size", value: ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
                Text("Library/AppData/\(app.id.uuidString)")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Button {
                    verify()
                } label: {
                    if isVerifying { ProgressView() } else { Label("Verify SHA-256", systemImage: "checkmark.shield") }
                }
                .disabled(isVerifying)
            } else {
                Text("Snapshot archive is unavailable.").font(.caption).foregroundStyle(.secondary)
            }
            if let result { Text(result).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
        }
        .padding(.vertical, 4)
    }

    private func verify() {
        guard let url = LibraryArchiveURLResolver.resolve(app.deactivatedDataArchiveURL) else { return }
        isVerifying = true
        result = nil
        Task {
            let verification = await Task.detached(priority: .userInitiated) { () -> String in
                do {
                    let archive = try LibraryAppDataArchive.decodeAndVerify(Data(contentsOf: url))
                    return "Verified SHA-256 · \(archive.sha256)"
                } catch {
                    return "Verification failed: \(error.localizedDescription)"
                }
            }.value
            result = verification
            isVerifying = false
        }
    }
}
