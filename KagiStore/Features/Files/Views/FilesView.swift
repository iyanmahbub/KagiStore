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
    @State private var advertisedTLSHost = LoopbackHTTPSHost.backloopHost(
        salt: UIDevice.current.identifierForVendor?.uuidString ?? "device"
    )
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
        externalManifestEnabled || !localInstallEntitlementsAvailable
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
        Section("Local HTTPS Installer") {
            Picker("Signed IPA", selection: $selectedInstallAppID) {
                Text("Choose an app").tag(nil as UUID?)
                ForEach(libraryApps.filter { $0.originKind == "signed" }) { app in
                    Text("\(app.name) · \(app.version)").tag(Optional(app.id))
                }
            }
            .disabled(isWorking || hasActiveInstallationSession)
            if localInstallEntitlementsAvailable {
                Button(tlsIdentityData == nil ? "Import TLS Identity (.p12)" : "Replace TLS Identity") {
                    showingTLSImporter = true
                }
                .disabled(isWorking || hasActiveInstallationSession)
                SecureField("TLS identity password", text: $tlsIdentityPassword)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .disabled(hasActiveInstallationSession)
                TextField("Advertised host from certificate", text: $advertisedTLSHost)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .disabled(hasActiveInstallationSession)
                if let hostIssue = LoopbackHTTPSHost.validationIssue(for: advertisedTLSHost) {
                    Label(hostIssue, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                } else if LoopbackHTTPSHost.usesBackloopCertificate(advertisedTLSHost) {
                    Text("Wildcard \(LoopbackHTTPSHost.backloopZone) resolves here; its TLS certificate must match.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Toggle("Use externally hosted manifest", isOn: $externalManifestEnabled)
                    .disabled(isWorking || hasActiveInstallationSession)
            } else {
                Label("iOS 18+ local install needs entitlements not included here. Use an HTTPS manifest.",
                      systemImage: "info.circle")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if isUsingExternalManifest {
                TextField("HTTPS manifest URL", text: $externalManifestURLText)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .disabled(hasActiveInstallationSession)
            }
            if let localInstallationSession {
                Link(destination: localInstallationSession.installationURL) {
                    Label("Open iOS installation handoff", systemImage: "arrow.down.app")
                }
                Text(localInstallationSession.installationURL.absoluteString)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
            }
            Text(localInstallationStateDescription)
                .font(.footnote)
                .foregroundStyle(.secondary)
            Button(localHTTPSInstaller == nil && localInstallationSession == nil ? "Start HTTPS Installer" : "Stop HTTPS Installer") {
                Task {
                    if localHTTPSInstaller == nil && localInstallationSession == nil {
                        await startLocalHTTPSInstaller()
                    } else {
                        await stopLocalHTTPSInstaller()
                    }
                }
            }
            .disabled(
                isWorking || (!hasActiveInstallationSession && (
                    isUsingExternalManifest
                        ? externalManifestURLText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        : selectedInstallAppID == nil || tlsIdentityData == nil
                ))
            )
            Text(isUsingExternalManifest
                 ? "The external HTTPS manifest must point to an IPA URL reachable by the installing device."
                 : "The TLS certificate must be trusted by the device and valid for the advertised host.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var localInstallationStateDescription: String {
        switch localInstallationState {
        case .idle:
            isUsingExternalManifest
                ? "Enter an HTTPS manifest URL to create an external installation handoff."
                : "Ready when a signed app and TLS identity are selected."
        case .preparing: "Preparing the temporary installation files…"
        case .serving: "The HTTPS manifest and IPA are available on the local listener."
        case .externalManifest: "An external HTTPS manifest is ready for the installation handoff."
        case .manifestRequested: "The manifest was requested by the installation client."
        case .ipaRequested: "The IPA download has started."
        case .ipaServed: "The IPA was served. iOS reports final installation status separately."
        case .stopped: "The local HTTPS session is stopped."
        case .failed(let reason): "Installer error: \(reason)"
        }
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
        guard let tlsIdentityData else {
            statusMessage = "Import a TLS identity before starting the local server."
            return
        }
        if let hostIssue = LoopbackHTTPSHost.validationIssue(for: advertisedTLSHost) {
            statusMessage = hostIssue
            return
        }

        isWorking = true
        defer { isWorking = false }
        do {
            let identity = try TLSIdentityImporter.identity(
                fromPKCS12: tlsIdentityData,
                password: tlsIdentityPassword,
                validFor: advertisedTLSHost
            )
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
