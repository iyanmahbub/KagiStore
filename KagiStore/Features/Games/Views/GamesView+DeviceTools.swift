// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreNetwork
import Storage
import SwiftData
import SwiftUI
import UIKit

extension GamesView {
    var pairingSection: some View {
        Section("Pairing Files") {
            Button {
                showingPairingImporter = true
            } label: {
                Label("Import Pairing File", systemImage: "square.and.arrow.down")
            }
            if pairingFiles.isEmpty {
                Text(
                    "Import a classic Lockdown pairing property list for AFC/JIT, "
                        + "or a Remote Pairing record to inspect and share it."
                )
                    .foregroundStyle(.secondary)
            } else {
                ForEach(pairingFiles, id: \.path) { fileURL in
                    PairingRecordRow(
                        fileURL: fileURL,
                        onShareToSideStore: { await sharePairing(fileURL, to: .sideStore) },
                        onShareToAltStore: { await sharePairing(fileURL, to: .altStore) }
                    )
                }
            }
            PairingTunnelNotice()
            Text("Classic Lockdown pairing (.plist/.mobiledevicepairing) over 10.7.0.1: Supported.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Text("iOS 17.4+ Remote Pairing (RPPairing/CDTunnel): Not Yet Supported (Planned).")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    func installOverTunnel() async {
        guard let selectedPairingFileURL, let selectedInstallAppID,
              let app = libraryApps.first(where: { $0.id == selectedInstallAppID }),
              let archiveURL = app.archiveURL else {
            statusMessage = "Choose a pairing record and a signed app first."
            return
        }
        isWorking = true
        tunnelInstallState = .validatingPairing
        defer { isWorking = false }
        await container.logger.record(.installationStarted)
        await container.diagnostics.record(
            domain: .games,
            operation: "tunnel-install",
            stage: "started",
            severity: .info,
            humanSummary: "Device tunnel installation started.",
            state: ["transport": "AFC", "address": AFCTunnelInstaller.defaultHost]
        )
        do {
            let record = try await container.pairingFileStore.readRecord(from: selectedPairingFileURL)
            try await performTunnelInstall(app, archiveURL: archiveURL, pairingData: record.data)
            tunnelInstallState = .completed
            await container.logger.record(.installationCompleted)
        } catch {
            let nsError = error as NSError
            tunnelInstallState = .failed(error.localizedDescription)
            await container.logger.record(.installationFailed)
            diagnosticEventID = await container.diagnostics.record(
                domain: .games,
                operation: "tunnel-install",
                stage: "failed",
                severity: .error,
                errorCode: "\(nsError.domain):\(nsError.code)",
                humanSummary: "Device tunnel installation failed.",
                technicalDetail: error.localizedDescription
            )
            statusMessage = error.localizedDescription
        }
    }

    private func performTunnelInstall(
        _ app: StoredLibraryApp,
        archiveURL: URL,
        pairingData: Data
    ) async throws {
        let installer = AFCTunnelInstaller(transport: AFCDeviceTransport())
        let reporter = TunnelInstallProgressReporter()
        let stream = await reporter.makeStream()
        let drain = Task { @MainActor in
            for await state in stream {
                tunnelInstallState = state
                await recordTunnelState(state)
            }
        }
        do {
            try await installer.installIPA(
                at: archiveURL,
                pairingData: pairingData,
                bundleIdentifier: app.bundleIdentifier
            ) { state in
                Task { await reporter.record(state) }
            }
        } catch {
            drain.cancel()
            throw error
        }
        try? await Task.sleep(for: .milliseconds(120))
        drain.cancel()
    }

    func recordTunnelState(_ state: AFCTunnelInstallState) async {
        let stage: String
        let severity: DiagnosticSeverity
        let summary: String
        var detail: String?
        var stateValues: [String: String] = ["transport": "AFC"]
        switch state {
        case .validatingPairing:
            stage = "pairing-validation"
            severity = .trace
            summary = "Validating tunnel authorization record."
        case .connecting:
            stage = "connecting"
            severity = .trace
            summary = "Connecting to the authorized device tunnel."
        case .uploading(let progress):
            stage = "upload-progress"
            severity = .trace
            summary = "Transferring archive through the device tunnel."
            stateValues["progressPercent"] = String(Int((progress * 100).rounded()))
        case .installing:
            stage = "install-request"
            severity = .info
            summary = "Submitting the staged archive for installation."
        case .renewingProfile:
            stage = "profile-renewal"
            severity = .info
            summary = "Renewing the application provisioning profile."
        case .completed:
            stage = "completed"
            severity = .info
            summary = "Device tunnel installation completed."
        case .failed(let message):
            stage = "transport-failed"
            severity = .error
            summary = "Device tunnel operation failed."
            detail = message
        }
        await container.diagnostics.record(
            domain: .games,
            operation: "tunnel-install",
            stage: stage,
            severity: severity,
            errorCode: nil,
            humanSummary: summary,
            technicalDetail: detail,
            state: stateValues
        )
    }

    /// Entry point for the JIT sheet; the inputs live in ``JITConfigurationSheet``.
    var jitSection: some View {
        Section("Just-in-Time Debugging") {
            Button {
                showingJITSheet = true
            } label: {
                Label(
                    bundleIdentifier.isEmpty ? "Configure JIT" : "Enable JIT for \(bundleIdentifier)",
                    systemImage: "bolt.horizontal.circle"
                )
            }
            .disabled(isWorking || pairingFiles.isEmpty)
            Text("Attaches debugserver over the authorized device tunnel to grant the selected app JIT.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    var sessionSection: some View {
        if let lastSession {
            Section("Active Session") {
                ActiveJITSessionCard(session: lastSession)
            }
        }
    }

    func enableJIT() async {
        isWorking = true
        defer { isWorking = false }
        await container.diagnostics.record(
            domain: .games,
            operation: "jit-handoff",
            stage: "started",
            severity: .info,
            humanSummary: "Just-in-time authorization request started."
        )
        do {
            guard let selectedPairingFileURL else {
                throw KagiError.unavailable("Select a pairing record first.")
            }
            let pairingRecord = try await container.pairingFileStore.readRecord(from: selectedPairingFileURL)
            try await container.jitEnabler.enableJIT(bundleIdentifier: bundleIdentifier,
                                                     pairingData: pairingRecord.data)
            lastSession = JITDebuggerClient.Session(
                bundleIdentifier: bundleIdentifier,
                debugServerHost: "\(AFCTunnelInstaller.defaultHost):\(JITDebuggerClient.defaultPort)"
            )
            statusMessage = "JIT request completed."
            await container.diagnostics.record(
                domain: .games,
                operation: "jit-handoff",
                stage: "completed",
                severity: .info,
                humanSummary: "Just-in-time authorization request completed."
            )
        } catch {
            let nsError = error as NSError
            statusMessage = error.localizedDescription
            diagnosticEventID = await container.diagnostics.record(
                domain: .games,
                operation: "jit-handoff",
                stage: "failed",
                severity: .error,
                errorCode: "\(nsError.domain):\(nsError.code)",
                humanSummary: "Just-in-time authorization request failed.",
                technicalDetail: error.localizedDescription
            )
        }
    }

    func importPairingFile(_ result: Result<[URL], any Error>) {
        guard case .success(let urls) = result, let fileURL = urls.first else {
            if case .failure(let error) = result { statusMessage = error.localizedDescription }
            return
        }
        Task {
            do {
                let maximumSize = Int64(PairingFileValidator.maximumFileSize)
                let data = try await Task.detached(priority: .userInitiated) {
                    let staged = try SecurityScopedFileCopier.copy(
                        from: fileURL,
                        to: try SecurityScopedFileCopier.applicationSupportDirectory(),
                        maximumSize: maximumSize
                    )
                    defer { try? FileManager.default.removeItem(at: staged) }
                    return try BoundedFileReader.read(from: staged, maximumSize: maximumSize)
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

    func refreshPairingFiles() async {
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

    func sharePairing(_ fileURL: URL, to destination: StoreHandoffDestination) async {
        do {
            let record = try await container.pairingFileStore.readRecord(from: fileURL)
            let handoff = try AppContainerBridge.pairingURL(data: record.data, destination: destination)
            openURL(handoff)
        } catch {
            statusMessage = error.localizedDescription
        }
    }

}

extension GamesView {
    func handoffIPA() {
        guard let url = URL(string: ipaURLText), url.scheme?.lowercased() == "https" else {
            statusMessage = "Enter a valid HTTPS IPA URL."
            return
        }
        do {
            openURL(try AppContainerBridge.handoffURL(for: url, variant: appContainerTarget))
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func handoffJIT() {
        do {
            openURL(try AppContainerBridge.jitLaunchURL(bundleIdentifier: bundleIdentifier,
                                                         variant: appContainerTarget))
        } catch {
            statusMessage = error.localizedDescription
        }
    }
}
