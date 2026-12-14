// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import Storage
import SwiftUI
import UIKit

extension FilesView {
    func toggleTransferServer() async {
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
            try await container.transferHubServer.setDestination(transferUploadDestination)
            await updateCredentials(isEnabled: requiresPassword)
            serverURL = try await container.transferHubServer.start()
            isServerRunning = true
            statusMessage = "Transfer server is ready on the local network."
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func updateCredentials(isEnabled: Bool) async {
        guard isEnabled else {
            await container.transferHubServer.setCredentials(nil)
            return
        }
        guard !transferUsername.isEmpty, !transferPassword.isEmpty else { return }
        await container.transferHubServer.setCredentials(
            TransferCredentials(username: transferUsername, password: transferPassword)
        )
    }

    func importTLSIdentity(_ result: Result<[URL], any Error>) {
        guard let fileURL = tlsIdentityURL(from: result) else { return }
        let generation = UUID()
        tlsImportGeneration = generation
        do {
            // Finish provider coordination before leaving the picker callback.
            let staged = try SecurityScopedFileCopier.copy(
                from: fileURL,
                to: try SecurityScopedFileCopier.applicationSupportDirectory(),
                maximumSize: AppContainer.maximumIncomingCredentialFileSize
            )
            Task { await loadTLSIdentity(staged, generation: generation) }
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    private func tlsIdentityURL(from result: Result<[URL], any Error>) -> URL? {
        switch result {
        case .failure(let error):
            statusMessage = error.localizedDescription
            return nil
        case .success(let urls):
            guard let fileURL = urls.first else { return nil }
            guard fileURL.pathExtension.lowercased() == "p12" else {
                statusMessage = "Choose a PKCS#12 identity file with a .p12 extension."
                return nil
            }
            return fileURL
        }
    }

    private func loadTLSIdentity(_ fileURL: URL, generation: UUID) async {
        do {
            let maximumSize = AppContainer.maximumIncomingCredentialFileSize
            let data = try await Task.detached(priority: .userInitiated) {
                defer { try? FileManager.default.removeItem(at: fileURL) }
                return try BoundedFileReader.read(from: fileURL, maximumSize: maximumSize)
            }.value
            guard tlsImportGeneration == generation else { return }
            tlsIdentityData = data
            statusMessage = "TLS identity imported for this session. Its private key remains in memory "
                + "only while Files is open."
        } catch BoundedFileReader.ReadError.emptyFile {
            if tlsImportGeneration == generation { statusMessage = "The TLS identity file is empty." }
        } catch BoundedFileReader.ReadError.exceedsMaximumSize {
            if tlsImportGeneration == generation { statusMessage = "The TLS identity exceeds the 32 MiB limit." }
        } catch {
            if tlsImportGeneration == generation { statusMessage = error.localizedDescription }
        }
    }

    func startLocalHTTPSInstaller() async {
        if await routePreferredInstaller() { return }
        if isUsingExternalManifest {
            await startExternalManifestSession()
            return
        }
        guard let selected = selectedSignedApp() else { return }
        if let hostIssue = LoopbackHTTPSHost.validationIssue(for: advertisedTLSHost) {
            statusMessage = hostIssue
            return
        }

        isWorking = true
        defer { isWorking = false }
        await container.diagnostics.record(
            domain: .files,
            operation: "local-https-install",
            stage: "server-starting",
            severity: .info,
            humanSummary: "Starting the local installation server."
        )
        do {
            try await startInstaller(for: selected.app, archiveURL: selected.archiveURL)
            await container.diagnostics.record(
                domain: .files,
                operation: "local-https-install",
                stage: "server-ready",
                severity: .info,
                humanSummary: "Local installation server is ready.",
                state: ["port": String(localInstallationSession?.manifestURL.port ?? 0)]
            )
        } catch {
            await failInstallerStartup(error)
        }
    }

    private func routePreferredInstaller() async -> Bool {
        switch preferredTransportEngine {
        case "pairingTunnel":
            await container.diagnostics.record(
                domain: .files,
                operation: "install-handoff",
                stage: "pairing-tunnel-selected",
                severity: .info,
                humanSummary: "Installation was routed to the device tunnel flow."
            )
            statusMessage = "Open Games & JIT to select a pairing record and install over the device tunnel."
            return true
        case "virtualContainer":
            await container.diagnostics.record(
                domain: .files,
                operation: "install-handoff",
                stage: "virtual-container-selected",
                severity: .info,
                humanSummary: "Installation was routed to an isolated app container."
            )
            statusMessage = "Open App Containers to import and launch the app inside an isolated profile."
            return true
        default:
            return false
        }
    }

    func startExternalManifestSession() async {
        let manifestText = externalManifestURLText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let externalManifest = URL(string: manifestText),
              externalManifest.scheme?.lowercased() == "https",
              externalManifest.host != nil else {
            statusMessage = "Enter a valid HTTPS external manifest URL."
            diagnosticEventID = await container.diagnostics.record(
                domain: .files,
                operation: "external-manifest",
                stage: "validation-failed",
                severity: .warning,
                humanSummary: "External manifest URL did not pass HTTPS validation."
            )
            return
        }
        do {
            let session = try LocalInstallManifest.externalSession(for: externalManifest)
            localInstallationSession = session
            localInstallationState = .externalManifest(
                manifestURL: session.manifestURL,
                installationURL: session.installationURL
            )
            await container.diagnostics.record(
                domain: .files,
                operation: "external-manifest",
                stage: "generated",
                severity: .info,
                humanSummary: "External installation manifest was generated.",
                state: ["host": session.manifestURL.host ?? "unknown"]
            )
        } catch {
            statusMessage = error.localizedDescription
            let nsError = error as NSError
            diagnosticEventID = await container.diagnostics.record(
                domain: .files,
                operation: "external-manifest",
                stage: "generation-failed",
                severity: .error,
                errorCode: "\(nsError.domain):\(nsError.code)",
                humanSummary: "External installation manifest could not be generated.",
                technicalDetail: error.localizedDescription
            )
        }
    }

    func selectedSignedApp() -> (app: StoredLibraryApp, archiveURL: URL)? {
        guard let selectedInstallAppID,
              let app = libraryApps.first(where: { $0.id == selectedInstallAppID }),
              let archiveURL = app.resolvedArchiveURL,
              FileManager.default.fileExists(atPath: archiveURL.path) else {
            statusMessage = "Select a signed IPA from the library first."
            return nil
        }
        return (app, archiveURL)
    }

    func startInstaller(for app: StoredLibraryApp, archiveURL: URL) async throws {
        let identityData = tlsIdentityData
        let identityPassword = tlsIdentityPassword
        let identityHost = advertisedTLSHost
        let installer = try await Task.detached(priority: .userInitiated) {
            let identity = try identityData.map { data in
                try TLSIdentityImporter.identity(
                    fromPKCS12: data,
                    password: identityPassword,
                    validFor: identityHost
                )
            }
            return LocalHTTPSInstaller(identity: identity)
        }.value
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
    }

    func failInstallerStartup(_ error: any Error) async {
        localStateTask?.cancel()
        localStateTask = nil
        await localHTTPSInstaller?.stop()
        localHTTPSInstaller = nil
        localInstallationSession = nil
        statusMessage = error.localizedDescription
        let nsError = error as NSError
        diagnosticEventID = await container.diagnostics.record(
            domain: .files,
            operation: "local-https-install",
            stage: "server-start-failed",
            severity: .error,
            errorCode: "\(nsError.domain):\(nsError.code)",
            humanSummary: "Local installation server could not be started.",
            technicalDetail: error.localizedDescription
        )
    }

    func exportLocalTrustProfile() {
        do {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("KagiStore-Local-TLS-Exports", isDirectory: true)
            localTrustProfileURL = try LocalHTTPSCertificateAuthority.exportTrustProfile(to: directory)
            statusMessage = "Exported a removable trust profile containing the public root certificate only."
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func exportLocalRootCertificate() {
        do {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("KagiStore-Local-TLS-Exports", isDirectory: true)
            localRootCertificateURL = try LocalHTTPSCertificateAuthority.exportRootCertificate(to: directory)
            statusMessage = "Exported the public root certificate. Its private key remains in this device's Keychain."
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func stopLocalHTTPSInstaller() async {
        localStateTask?.cancel()
        localStateTask = nil
        await localHTTPSInstaller?.stop()
        localHTTPSInstaller = nil
        localInstallationSession = nil
        localInstallationState = .stopped
        await container.diagnostics.record(
            domain: .files,
            operation: "local-https-install",
            stage: "stopped",
            severity: .info,
            humanSummary: "Local installation session stopped."
        )
    }

}

extension FilesView {
    func refreshStorageMetrics() {
        do {
            cacheMetrics = try StorageCleaner.metrics()
        } catch {
            statusMessage = error.localizedDescription
        }
    }
}
