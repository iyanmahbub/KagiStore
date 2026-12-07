// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Network
import Storage
import SwiftData
import SwiftUI
import UIKit

/// Files domain entry point.
public enum FilesFeature {
    /// Sub-tab shown by the Files console.
    public enum Mode: String, CaseIterable, Identifiable {
        case transfer, httpsInstaller, storage

        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .transfer: "Wi-Fi Transfer"
            case .httpsInstaller: "HTTPS Installer"
            case .storage: "Storage"
            }
        }
        public var symbol: String {
            switch self {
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

    @Query(sort: \StoredLibraryApp.addedAt, order: .reverse) private var libraryApps: [StoredLibraryApp]
    @State private var section: FilesFeature.Mode = .transfer
    @State private var isServerRunning = false
    @State private var serverURL: URL?
    @State private var requiresPassword = false
    @State private var transferUsername = ""
    @State private var transferPassword = ""
    @State private var tlsIdentityData: Data?
    @State private var tlsIdentityPassword = ""
    @State private var tlsImportGeneration = UUID()
    @State private var advertisedTLSHost = LoopbackHTTPSHost.localHost
    @State private var localTrustProfileURL: URL?
    @State private var localRootCertificateURL: URL?
    @State private var localHTTPSInstaller: LocalHTTPSInstaller?
    @State private var localInstallationSession: LocalInstallationSession?
    @State private var localInstallationState: LocalInstallationState = .idle
    @State private var localStateTask: Task<Void, Never>?
    @State private var selectedInstallAppID: UUID?
    @State private var externalManifestEnabled = false
    @State private var externalManifestURLText = ""
    @State private var showingTLSImporter = false
    @State private var cacheMetrics = StorageMetrics(cachedFileCount: 0, cacheBytes: 0)
    @State private var isWorking = false
    @State private var statusMessage: String?

    private var hasActiveInstallationSession: Bool {
        localHTTPSInstaller != nil || localInstallationSession != nil
    }

    /// iOS 18+ requires Apple-provisioned local-install entitlements that this target does not include.
    private var localInstallEntitlementsAvailable: Bool {
        guard #available(iOS 18.0, *) else { return true }
        return Bundle.main.object(forInfoDictionaryKey: "KagiStoreLocalInstallEntitlementsAvailable") as? Bool ?? false
    }

    private var isUsingExternalManifest: Bool {
        externalManifestEnabled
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
            case .transfer: transferSection
            case .httpsInstaller: httpsInstallerSection
            case .storage: storageSection
            }
        }
        .navigationTitle("Files")
        .task {
            refreshStorageMetrics()
            requiresPassword = await container.transferHubServer.requiresAuthentication()
            if let address = await container.transferHubServer.currentAddress(), let url = address.url {
                serverURL = url
                isServerRunning = true
            }
        }
        .onChange(of: requiresPassword) { _, enabled in
            Task { await updateCredentials(isEnabled: enabled) }
        }
        .fileImporter(
            isPresented: $showingTLSImporter,
            allowedContentTypes: [.data],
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
            Button("OK", role: .cancel) { statusMessage = nil }
        } message: {
            Text(statusMessage ?? "")
        }
    }

    private var transferSection: some View {
        Section("Wi-Fi Transfer") {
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
            .disabled(isWorking || (!isServerRunning && requiresPassword && (transferUsername.isEmpty || transferPassword.isEmpty)))
            if isServerRunning {
                Text(requiresPassword
                     ? "Basic Authentication protects all routes; HTTP still sends credentials and files unencrypted."
                     : "No password: any Wi-Fi device can read, upload, or delete transfer files.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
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
            externalManifestEnabled: $externalManifestEnabled,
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

    private var storageSection: some View {
        Section("Received Files") {
            NavigationLink {
                TransferHistoryView(container: container)
            } label: {
                Label("Browse transferred files", systemImage: "tray.full")
            }
        }
        Section("Storage Cleaner") {
            LabeledContent("Cached files", value: "\(cacheMetrics.cachedFileCount)")
            LabeledContent("Cache size", value: ByteCountFormatter.string(fromByteCount: cacheMetrics.cacheBytes, countStyle: .file))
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
        }
    }

    private func toggleTransferServer() async {
        isWorking = true
        defer { isWorking = false }
        do {
            if isServerRunning {
                await container.transferHubServer.stop()
                serverURL = nil
                isServerRunning = false
                statusMessage = "Transfer server stopped."
                return
            }
            if requiresPassword && (transferUsername.isEmpty || transferPassword.isEmpty) {
                statusMessage = "Enter a username and password before starting the transfer server."
                return
            }
            await updateCredentials(isEnabled: requiresPassword)
            serverURL = try await container.transferHubServer.start()
            isServerRunning = true
            statusMessage = "Transfer server is ready on the local network."
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    private func updateCredentials(isEnabled: Bool) async {
        guard isEnabled else {
            await container.transferHubServer.setCredentials(nil)
            return
        }
        guard !transferUsername.isEmpty, !transferPassword.isEmpty else { return }
        await container.transferHubServer.setCredentials(
            TransferCredentials(username: transferUsername, password: transferPassword)
        )
    }

    private func importTLSIdentity(_ result: Result<[URL], any Error>) {
        guard case .success(let urls) = result, let fileURL = urls.first else {
            if case .failure(let error) = result { statusMessage = error.localizedDescription }
            return
        }
        guard fileURL.pathExtension.lowercased() == "p12" else {
            statusMessage = "Choose a PKCS#12 identity file with a .p12 extension."
            return
        }
        let generation = UUID()
        tlsImportGeneration = generation
        Task {
            let didStartAccess = fileURL.startAccessingSecurityScopedResource()
            defer {
                if didStartAccess { fileURL.stopAccessingSecurityScopedResource() }
            }
            do {
                let maximumSize = AppContainer.maximumIncomingCredentialFileSize
                let data = try await Task.detached(priority: .userInitiated) {
                    try BoundedFileReader.read(from: fileURL, maximumSize: maximumSize)
                }.value
                guard tlsImportGeneration == generation else { return }
                tlsIdentityData = data
                statusMessage = "TLS identity imported for this session. Its private key remains in memory only while Files is open."
            } catch BoundedFileReader.ReadError.emptyFile {
                if tlsImportGeneration == generation { statusMessage = "The TLS identity file is empty." }
            } catch BoundedFileReader.ReadError.exceedsMaximumSize {
                if tlsImportGeneration == generation { statusMessage = "The TLS identity exceeds the 32 MiB limit." }
            } catch {
                if tlsImportGeneration == generation { statusMessage = error.localizedDescription }
            }
        }
    }

    private func startLocalHTTPSInstaller() async {
        if isUsingExternalManifest {
            let manifestText = externalManifestURLText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let externalManifest = URL(string: manifestText),
                  externalManifest.scheme?.lowercased() == "https",
                  externalManifest.host != nil else {
                statusMessage = "Enter a valid HTTPS external manifest URL."
                return
            }
            do {
                let session = try LocalInstallManifest.externalSession(for: externalManifest)
                localInstallationSession = session
                localInstallationState = .externalManifest(
                    manifestURL: session.manifestURL,
                    installationURL: session.installationURL
                )
            } catch {
                statusMessage = error.localizedDescription
            }
            return
        }
        guard let selectedInstallAppID,
              let app = libraryApps.first(where: { $0.id == selectedInstallAppID }),
              let archiveURL = app.archiveURL,
              FileManager.default.fileExists(atPath: archiveURL.path) else {
            statusMessage = "Select a signed IPA from the library first."
            return
        }
        if let hostIssue = LoopbackHTTPSHost.validationIssue(for: advertisedTLSHost) {
            statusMessage = hostIssue
            return
        }

        isWorking = true
        defer { isWorking = false }
        do {
            let identity = try tlsIdentityData.map { data in
                try TLSIdentityImporter.identity(
                    fromPKCS12: data,
                    password: tlsIdentityPassword,
                    validFor: advertisedTLSHost
                )
            }
            let installer = LocalHTTPSInstaller(identity: identity)
            localHTTPSInstaller = installer
            let updates = await installer.stateUpdates()
            localStateTask = Task { @MainActor in
                for await state in updates {
                    localInstallationState = state
                }
            }
            let session = try await installer.start(
                ipaURL: archiveURL,
                metadata: LocalInstallManifestMetadata(
                    bundleIdentifier: app.bundleIdentifier,
                    displayName: app.name,
                    version: app.version
                ),
                advertisedHost: advertisedTLSHost,
                customEntitlementsAvailable: localInstallEntitlementsAvailable
            )
            localInstallationSession = session
            localInstallationState = await installer.currentState()
        } catch {
            localStateTask?.cancel()
            localStateTask = nil
            await localHTTPSInstaller?.stop()
            localHTTPSInstaller = nil
            localInstallationSession = nil
            statusMessage = error.localizedDescription
        }
    }

    private func exportLocalTrustProfile() {
        do {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("KagiStore-Local-TLS-Exports", isDirectory: true)
            localTrustProfileURL = try LocalHTTPSCertificateAuthority.exportTrustProfile(to: directory)
            statusMessage = "Exported a removable trust profile containing the public root certificate only."
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    private func exportLocalRootCertificate() {
        do {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("KagiStore-Local-TLS-Exports", isDirectory: true)
            localRootCertificateURL = try LocalHTTPSCertificateAuthority.exportRootCertificate(to: directory)
            statusMessage = "Exported the public root certificate. Its private key remains in this device's Keychain."
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    private func stopLocalHTTPSInstaller() async {
        localStateTask?.cancel()
        localStateTask = nil
        await localHTTPSInstaller?.stop()
        localHTTPSInstaller = nil
        localInstallationSession = nil
        localInstallationState = .stopped
    }

    private func refreshStorageMetrics() {
        do {
            cacheMetrics = try StorageCleaner.metrics()
        } catch {
            statusMessage = error.localizedDescription
        }
    }
}
