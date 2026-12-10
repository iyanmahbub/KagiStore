// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreNetwork
import Storage
import SwiftData
import SwiftUI
import UIKit

/// Games domain entry point: pairing records, JIT sessions, and app-container handoff.
public enum GamesFeature {
    /// Where a pairing record or IPA handoff should be routed.
    public enum HandoffDestination: String, CaseIterable, Identifiable {
        case sideStore, altStore

        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .sideStore: "SideStore"
            case .altStore: "AltStore"
            }
        }
        public var destination: StoreHandoffDestination {
            switch self {
            case .sideStore: .sideStore
            case .altStore: .altStore
            }
        }
    }
}

/// Device-tunnel, JIT, and app-container console.
struct GamesView: View {
    let container: AppContainer

    @Environment(\.openURL) private var openURL
    @Query(sort: \StoredLibraryApp.addedAt, order: .reverse) private var libraryApps: [StoredLibraryApp]
    @State private var pairingFiles: [URL] = []
    @State private var selectedPairingFileURL: URL?
    @State private var bundleIdentifier = ""
    @State private var ipaURLText = ""
    @State private var appContainerTarget = AppContainerHost.primary
    @State private var showingPairingImporter = false
    @State private var isWorking = false
    @State private var statusMessage: String?
    @State private var lastSession: JITDebuggerClient.Session?
    @State private var selectedInstallAppID: UUID?
    @State private var tunnelInstallState: AFCTunnelInstallState?
    @State private var showingJITSheet = false

    var body: some View {
        List {
            pairingSection
            PairingTunnelInstallCard(
                libraryApps: libraryApps,
                selectedAppID: $selectedInstallAppID,
                hasPairingRecord: selectedPairingFileURL != nil,
                state: $tunnelInstallState,
                isWorking: isWorking,
                onInstall: { Task { await installOverTunnel() } }
            )
            jitSection
            AppContainerHandoffCard(
                variant: $appContainerTarget,
                ipaURLText: $ipaURLText,
                bundleIdentifier: bundleIdentifier,
                onSendIPA: handoffIPA,
                onOpenJIT: handoffJIT
            )
            sessionSection
        }
        .navigationTitle("Games & JIT")
        .sheet(isPresented: $showingPairingImporter) {
            PairingImportSheet(onPick: importPairingFile)
        }
        .sheet(isPresented: $showingJITSheet) {
            JITConfigurationSheet(
                pairingFiles: pairingFiles,
                selectedPairingFileURL: $selectedPairingFileURL,
                bundleIdentifier: $bundleIdentifier,
                isWorking: isWorking,
                onSubmit: { Task { await enableJIT() } }
            )
        }
        .task {
            await refreshPairingFiles()
        }
        .alert("Games & JIT", isPresented: Binding(
            get: { statusMessage != nil },
            set: { if !$0 { statusMessage = nil } }
        )) {
            Button("OK", role: .cancel) { statusMessage = nil }
        } message: {
            Text(statusMessage ?? "")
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
            Text(
                "The current AFC/JIT transports accept classic Lockdown pairing only. "
                    + "Remote Pairing records can be validated and shared, but an RPPairing/"
                    + "TLS-PSK/CDTunnel provider is not bundled."
            )
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private func installOverTunnel() async {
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
        do {
            let record = try await container.pairingFileStore.readRecord(from: selectedPairingFileURL)
            let installer = AFCTunnelInstaller(transport: AFCDeviceTransport())
            // `@State` cannot be captured by the escaping sendable progress closure, so
            // bridge through an actor that the view drains on the main actor.
            let reporter = TunnelInstallProgressReporter()
            let stream = await reporter.makeStream()
            let drain = Task { @MainActor in
                for await state in stream {
                    tunnelInstallState = state
                }
            }
            do {
                try await installer.installIPA(
                    at: archiveURL,
                    pairingData: record.data,
                    bundleIdentifier: app.bundleIdentifier
                ) { state in
                    Task { await reporter.record(state) }
                }
            } catch {
                drain.cancel()
                throw error
            }
            // Let the terminal `.completed` event reach the UI before tearing the stream down.
            try? await Task.sleep(for: .milliseconds(120))
            drain.cancel()
            tunnelInstallState = .completed
            await container.logger.record(.installationCompleted)
        } catch {
            tunnelInstallState = .failed(error.localizedDescription)
            await container.logger.record(.installationFailed)
            statusMessage = error.localizedDescription
        }
    }

    /// Entry point for the JIT sheet; the inputs live in ``JITConfigurationSheet``.
    private var jitSection: some View {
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
    private var sessionSection: some View {
        if let lastSession {
            Section("Active Session") {
                ActiveJITSessionCard(session: lastSession)
            }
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
            try await container.jitEnabler.enableJIT(bundleIdentifier: bundleIdentifier,
                                                     pairingData: pairingRecord.data)
            lastSession = JITDebuggerClient.Session(
                bundleIdentifier: bundleIdentifier,
                debugServerHost: "\(AFCTunnelInstaller.defaultHost):\(JITDebuggerClient.defaultPort)"
            )
            statusMessage = "JIT request completed."
        } catch {
            statusMessage = error.localizedDescription
        }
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
            let handoff = try AppContainerBridge.pairingURL(data: record.data, destination: destination)
            openURL(handoff)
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
            openURL(try AppContainerBridge.handoffURL(for: url, variant: appContainerTarget))
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    private func handoffJIT() {
        do {
            openURL(try AppContainerBridge.jitLaunchURL(bundleIdentifier: bundleIdentifier,
                                                         variant: appContainerTarget))
        } catch {
            statusMessage = error.localizedDescription
        }
    }
}
