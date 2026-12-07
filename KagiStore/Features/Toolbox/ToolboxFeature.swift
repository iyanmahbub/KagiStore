// Copyright (c) KagiStore. All rights reserved.

import CoreDomain
import CoreInfrastructure
import Foundation
import InstallerEngine
import LocalAuthentication
import SwiftData
import SwiftUI
import TransferServer
import UniformTypeIdentifiers
import UIKit

/// Entry namespace for the Toolbox feature.
public enum ToolboxFeature {}

/// Local transfer, pairing, JIT, handoff, and cache tools.
struct ToolboxFeatureView: View {
    let container: AppContainer

    @Environment(\.openURL) private var openURL
    @Query private var certificates: [StoredCertificate]
    @Query(sort: \StoredLibraryApp.addedAt, order: .reverse) private var libraryApps: [StoredLibraryApp]
    @State private var isServerRunning = false
    @State private var serverURL: URL?
    @State private var requiresPassword = false
    @State private var transferUsername = ""
    @State private var transferPassword = ""
    @State private var pairingFiles: [URL] = []
    @State private var selectedPairingFileURL: URL?
    @State private var bundleIdentifier = ""
    @State private var ipaURLText = ""
    @State private var liveContainerTarget = LiveContainerVariant.primary
    @State private var tlsIdentityData: Data?
    @State private var tlsIdentityPassword = ""
    @State private var tlsImportGeneration = UUID()
    @State private var advertisedTLSHost = TransferHubServer.currentLANIPv4Address() ?? ""
    @State private var localHTTPSInstaller: LocalHTTPSInstaller?
    @State private var localInstallationSession: LocalInstallationSession?
    @State private var localInstallationState: LocalInstallationState = .idle
    @State private var localStateTask: Task<Void, Never>?
    @State private var selectedInstallAppID: UUID?
    @State private var externalManifestEnabled = false
    @State private var externalManifestURLText = ""
    @State private var showingTLSImporter = false
    @State private var cacheMetrics = StorageMetrics(cachedFileCount: 0, cacheBytes: 0)
    @State private var selectedCertificateID: UUID?
    @State private var certificateExportURL: URL?
    @State private var showingPairingImporter = false
    @State private var showingCertificateConfirmation = false
    @State private var isWorking = false
    @State private var statusMessage: String?

    private var hasActiveInstallationSession: Bool {
        localHTTPSInstaller != nil || localInstallationSession != nil
    }

    var body: some View {
        List {
            localHTTPSSection
            transferSection
            pairingSection
            jitSection
            liveContainerSection
            certificateSection
            storageSection
        }
        .navigationTitle("Toolbox")
        .fileImporter(
            isPresented: $showingPairingImporter,
            allowedContentTypes: [.data, .propertyList],
            allowsMultipleSelection: false,
            onCompletion: importPairingFile
        )
        .fileImporter(
            isPresented: $showingTLSImporter,
            allowedContentTypes: [.data],
            allowsMultipleSelection: false,
            onCompletion: importTLSIdentity
        )
        .task {
            await refreshPairingFiles()
            refreshStorageMetrics()
            if selectedCertificateID == nil {
                selectedCertificateID = certificates.first?.id
            }
            requiresPassword = await container.transferHubServer.requiresAuthentication()
            if let address = await container.transferHubServer.currentAddress(), let url = address.url {
                serverURL = url
                isServerRunning = true
            }
        }
        .onChange(of: requiresPassword) { _, enabled in
            Task { await updateCredentials(isEnabled: enabled) }
        }
        .onChange(of: selectedCertificateID) { _, _ in
            if let certificateExportURL {
                try? FileManager.default.removeItem(at: certificateExportURL)
                self.certificateExportURL = nil
            }
        }
        .onDisappear {
            if let certificateExportURL {
                try? FileManager.default.removeItem(at: certificateExportURL)
                self.certificateExportURL = nil
            }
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
        .alert("Toolbox", isPresented: Binding(
            get: { statusMessage != nil },
            set: { if !$0 { statusMessage = nil } }
        )) {
            Button("OK", role: .cancel) { statusMessage = nil }
        } message: {
            Text(statusMessage ?? "")
        }
        .confirmationDialog(
            "The handoff URL is not a secure transport. Continue only if the .p12 is passphrase-protected and you trust the destination.",
            isPresented: $showingCertificateConfirmation,
            titleVisibility: .visible
        ) {
            Button("Continue to SideStore") { Task { await shareCertificate(to: .sideStore) } }
            Button("Continue to AltStore") { Task { await shareCertificate(to: .altStore) } }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var localHTTPSSection: some View {
        Section("Local HTTPS Installer") {
            Picker("Signed IPA", selection: $selectedInstallAppID) {
                Text("Choose an app").tag(nil as UUID?)
                ForEach(libraryApps.filter { $0.originKind == "signed" }) { app in
                    Text("\(app.name) · \(app.version)").tag(Optional(app.id))
                }
            }
            .disabled(isWorking || hasActiveInstallationSession)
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
            Toggle("Use externally hosted manifest", isOn: $externalManifestEnabled)
                .disabled(isWorking || hasActiveInstallationSession)
            if externalManifestEnabled {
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
                    externalManifestEnabled
                        ? externalManifestURLText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        : selectedInstallAppID == nil || tlsIdentityData == nil
                ))
            )
            Text("A TLS identity must be trusted by the device and valid for the advertised host. Public certificate packs are not included; external manifests remain available as a fallback.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var localInstallationStateDescription: String {
        switch localInstallationState {
        case .idle:
            externalManifestEnabled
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
                Text("The server uses HTTP. Basic Authentication does not encrypt traffic; use only on a trusted Wi-Fi network.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var pairingSection: some View {
        Section("Pairing Files") {
            Button {
                showingPairingImporter = true
            } label: {
                Label("Import Pairing File", systemImage: "square.and.arrow.down")
            }
            if pairingFiles.isEmpty {
                Text("Import a Lockdown or Remote Pairing property list to connect a device tunnel.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(pairingFiles, id: \.path) { fileURL in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(fileURL.lastPathComponent)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                        HStack {
                            ShareLink(item: fileURL) {
                                Label("Export", systemImage: "square.and.arrow.up")
                            }
                            Button("SideStore") { Task { await sharePairing(fileURL, to: .sideStore) } }
                            Button("AltStore") { Task { await sharePairing(fileURL, to: .altStore) } }
                        }
                        .font(.caption)
                    }
                    .padding(.vertical, 4)
                }
            }
            Text("Pairing records contain private device credentials. Share only with an app and device you trust.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var jitSection: some View {
        Section("Just-in-Time Debugging") {
            Picker("Pairing record", selection: $selectedPairingFileURL) {
                Text("Choose a pairing record").tag(nil as URL?)
                ForEach(pairingFiles, id: \.self) { fileURL in
                    Text(fileURL.lastPathComponent).tag(Optional(fileURL))
                }
            }
            .disabled(isWorking || pairingFiles.isEmpty)
            TextField("App bundle identifier", text: $bundleIdentifier)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Enable JIT over Pairing Tunnel") {
                Task { await enableJIT() }
            }
            .disabled(isWorking || bundleIdentifier.isEmpty || selectedPairingFileURL == nil)
            Text("Requires an authorized device-service pairing tunnel. The active build reports when that transport is not available.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var liveContainerSection: some View {
        Section("LiveContainer Handoff") {
            Picker("LiveContainer instance", selection: $liveContainerTarget) {
                ForEach(LiveContainerVariant.allCases) { target in
                    Text(target.rawValue).tag(target)
                }
            }
            TextField("HTTPS IPA URL", text: $ipaURLText)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Send IPA to \(liveContainerTarget.rawValue)") {
                handoffIPA()
            }
            .disabled(ipaURLText.isEmpty)
            Button("Open JIT in \(liveContainerTarget.rawValue)") {
                handoffJIT()
            }
            .disabled(bundleIdentifier.isEmpty)
        }
    }

    private var certificateSection: some View {
        Section("Certificate Sharing") {
            Picker("Signing certificate", selection: $selectedCertificateID) {
                Text("Choose a certificate").tag(nil as UUID?)
                ForEach(certificates) { certificate in
                    Text(certificate.name).tag(Optional(certificate.id))
                }
            }
            .disabled(certificateExportURL != nil || isWorking)
            if let certificateExportURL {
                ShareLink(item: certificateExportURL) {
                    Label("Share .p12 file", systemImage: "square.and.arrow.up")
                }
                Button("Discard temporary export", role: .destructive) {
                    try? FileManager.default.removeItem(at: certificateExportURL)
                    self.certificateExportURL = nil
                }
            } else {
                Button("Prepare .p12 Handoff") {
                    Task { await prepareCertificateExport() }
                }
                .disabled(selectedCertificateID == nil || isWorking)
            }
            if certificateExportURL != nil {
                Button("Create SideStore or AltStore Handoff") {
                    showingCertificateConfirmation = true
                }
            }
            Text("Export requires device authentication. Verify that the .p12 is passphrase-protected, and share its password through a separate trusted channel.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var storageSection: some View {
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
                statusMessage = "TLS identity imported for this session. Its private key remains in memory only while Toolbox is open."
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
        if externalManifestEnabled {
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
        guard !advertisedTLSHost.isEmpty else {
            statusMessage = "Enter the local host name covered by the TLS identity."
            return
        }

        isWorking = true
        defer { isWorking = false }
        do {
            let identity = try TLSIdentityImporter.identity(fromPKCS12: tlsIdentityData, password: tlsIdentityPassword)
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
                advertisedHost: advertisedTLSHost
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

    private func importPairingFile(_ result: Result<[URL], any Error>) {
        guard case .success(let urls) = result, let fileURL = urls.first else {
            if case .failure(let error) = result { statusMessage = error.localizedDescription }
            return
        }
        Task {
            let didStartAccess = fileURL.startAccessingSecurityScopedResource()
            defer {
                if didStartAccess { fileURL.stopAccessingSecurityScopedResource() }
            }
            do {
                let maximumSize = Int64(PairingFileValidator.maximumFileSize)
                let data = try await Task.detached(priority: .userInitiated) {
                    try BoundedFileReader.read(from: fileURL, maximumSize: maximumSize)
                }.value
                let importedURL = try await container.pairingFileStore.importFile(
                    data,
                    suggestedName: fileURL.deletingPathExtension().lastPathComponent
                )
                await refreshPairingFiles()
                selectedPairingFileURL = importedURL
                statusMessage = "Pairing file validated and imported."
            } catch BoundedFileReader.ReadError.emptyFile {
                statusMessage = "The pairing file is empty."
            } catch BoundedFileReader.ReadError.exceedsMaximumSize {
                statusMessage = "The pairing file exceeds the 16 MiB limit."
            } catch {
                statusMessage = error.localizedDescription
            }
        }
    }

    private func refreshPairingFiles() async {
        do {
            pairingFiles = try await container.pairingFileStore.records()
            if let selectedPairingFileURL {
                if !pairingFiles.contains(selectedPairingFileURL) {
                    self.selectedPairingFileURL = pairingFiles.first
                }
            } else {
                selectedPairingFileURL = pairingFiles.first
            }
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    private func sharePairing(_ fileURL: URL, to destination: StoreHandoffDestination) async {
        do {
            let record = try await container.pairingFileStore.readRecord(from: fileURL)
            let handoff = try LiveContainerBridge.pairingURL(data: record.data, destination: destination)
            openURL(handoff)
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    private func enableJIT() async {
        isWorking = true
        defer { isWorking = false }
        do {
            guard let selectedPairingFileURL else {
                throw KagiError.unavailable("Select a pairing record first.")
            }
            let pairingRecord = try await container.pairingFileStore.readRecord(from: selectedPairingFileURL)
            try await container.jitEnabler.enableJIT(bundleIdentifier: bundleIdentifier, pairingData: pairingRecord.data)
            statusMessage = "JIT request completed."
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    private func handoffIPA() {
        guard let url = URL(string: ipaURLText), url.scheme?.lowercased() == "https" else {
            statusMessage = "Enter a valid HTTPS IPA URL."
            return
        }
        do {
            openURL(try LiveContainerBridge.handoffURL(for: url, variant: liveContainerTarget))
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    private func handoffJIT() {
        do {
            openURL(try LiveContainerBridge.jitLaunchURL(bundleIdentifier: bundleIdentifier, variant: liveContainerTarget))
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    private func prepareCertificateExport() async {
        guard let selectedCertificateID,
              let certificate = certificates.first(where: { $0.id == selectedCertificateID }) else {
            statusMessage = "Select a signing certificate first."
            return
        }
        let context = LAContext()
        var authenticationError: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &authenticationError) else {
            statusMessage = authenticationError?.localizedDescription ?? "Device authentication is unavailable."
            return
        }
        isWorking = true
        defer { isWorking = false }
        do {
            try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Authenticate before sharing a signing certificate.")
            guard let data = try await container.vault.data(for: CertificateVaultKeys.p12(certificate.id)) else {
                throw KagiError.storage("The certificate is not available in the Keychain Vault.")
            }
            let exportURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("\(certificate.name.replacingOccurrences(of: " ", with: "-"))-\(UUID().uuidString.prefix(6)).p12")
            try data.write(to: exportURL, options: [.atomic, .completeFileProtection])
            certificateExportURL = exportURL
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    private func shareCertificate(to destination: StoreHandoffDestination) async {
        guard let certificateExportURL else { return }
        do {
            let data = try Data(contentsOf: certificateExportURL)
            let handoff = try LiveContainerBridge.certificateURL(data: data, destination: destination)
            openURL(handoff)
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    private func refreshStorageMetrics() {
        do {
            cacheMetrics = try StorageCleaner.metrics()
        } catch {
            statusMessage = error.localizedDescription
        }
    }
}
