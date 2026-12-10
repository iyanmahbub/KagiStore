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
    @Query(sort: \StoredDiscoverApp.updatedAt, order: .reverse) private var cachedApps: [StoredDiscoverApp]
    @Query(sort: \StoredRepoSource.name) private var sources: [StoredRepoSource]
    @State private var selectedGameFilters: Set<GameCatalogFilter> = []
    @State private var selectedGameListing: GroupedAppListing?
    @State private var selectedChartPage = 0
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
    @State private var showingDiagnosticLog = false
    @State private var diagnosticEventID: UUID?

    var body: some View {
        List {
            if let spotlight = gameListings.first {
                Section("Today Spotlight") {
                    spotlightCard(spotlight)
                }
            }
            gameFilterSection
            gameChartsSection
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
        .sheet(item: $selectedGameListing) { listing in
            AppDetailView(listing: listing, container: container, manager: container.downloads)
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
        .sheet(isPresented: $showingDiagnosticLog) {
            ActivityLogsView(logger: container.diagnostics, initialEventID: diagnosticEventID) {
                showingDiagnosticLog = false
            }
        }
        .task {
            await refreshPairingFiles()
        }
        .alert("Games & JIT", isPresented: Binding(
            get: { statusMessage != nil },
            set: { if !$0 { statusMessage = nil } }
        )) {
            Button("View Diagnostic Log") { showingDiagnosticLog = true }
            Button("OK", role: .cancel) { statusMessage = nil }
        } message: {
            Text(statusMessage ?? "")
        }
    }

    private var gameListings: [GroupedAppListing] {
        GamesCatalogResolver.resolve(
            packages: cachedApps.map(\.storefrontPackage),
            filters: selectedGameFilters
        )
    }

    private var gameFilterSection: some View {
        Section("Browse & Filter") {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(GameCatalogFilter.allCases) { filter in
                        let isSelected = selectedGameFilters.contains(filter)
                        Button {
                            if isSelected {
                                selectedGameFilters.remove(filter)
                            } else {
                                selectedGameFilters.insert(filter)
                            }
                        } label: {
                            Label(filter.title, systemImage: filter.symbol)
                                .font(.caption.weight(.medium))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(
                                    isSelected ? Color.accentColor.opacity(0.16) : Color.clear,
                                    in: Capsule()
                                )
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
            }
            .contentMargins(.horizontal, 4)
        }
    }

    private var chartPages: [(title: String, listings: [GroupedAppListing])] {
        let top = gameListings.sorted { left, right in
            if left.sourceCount != right.sourceCount { return left.sourceCount > right.sourceCount }
            return left.bundleIdentifier.localizedStandardCompare(right.bundleIdentifier) == .orderedAscending
        }
        let recent = gameListings.sorted { left, right in
            let leftDate = left.apps.compactMap(\.releaseDate).max() ?? .distantPast
            let rightDate = right.apps.compactMap(\.releaseDate).max() ?? .distantPast
            if leftDate != rightDate { return leftDate > rightDate }
            return left.bundleIdentifier.localizedStandardCompare(right.bundleIdentifier) == .orderedAscending
        }
        return [("Top Games & Emulators", top), ("Recently Updated", recent)]
    }

    private var gameChartsSection: some View {
        Section("Charts") {
            if gameListings.isEmpty {
                ContentUnavailableView(
                    "No games in your sources",
                    systemImage: "gamecontroller",
                    description: Text("Refresh repositories or adjust the capability filters.")
                )
            } else {
                TabView(selection: $selectedChartPage) {
                    ForEach(Array(chartPages.enumerated()), id: \.offset) { page in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(page.element.title)
                                .font(.headline)
                                .padding(.horizontal, 6)
                            ForEach(Array(page.element.listings.prefix(3).enumerated()), id: \.element.id) { row in
                                gameRow(row.element, rank: row.offset + 1)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(12)
                        .crystalSurface(cornerRadius: 20, tint: AppTheme.accent)
                        .tag(page.offset)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .automatic))
                .frame(height: 340)
            }
        }
    }

    private func spotlightCard(_ listing: GroupedAppListing) -> some View {
        let package = listing.apps.first
        return Button { selectedGameListing = listing } label: {
            HStack(spacing: 14) {
                gameArtwork(package?.iconURL, size: 76)
                VStack(alignment: .leading, spacing: 6) {
                    Text(package?.name ?? listing.bundleIdentifier)
                        .font(.title3.bold())
                        .foregroundStyle(.white)
                        .lineLimit(2)
                    Text("\(listing.sourceCount) sources · \(package?.version ?? "Unknown")")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.82))
                    Text("TODAY'S SPOTLIGHT")
                        .font(.caption2.weight(.bold))
                        .tracking(0.8)
                        .foregroundStyle(.white.opacity(0.75))
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .foregroundStyle(.white.opacity(0.75))
            }
            .padding(16)
            .background(
                LinearGradient(
                    colors: [.purple.opacity(0.88), .blue.opacity(0.9), .teal.opacity(0.8)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                in: RoundedRectangle(cornerRadius: 22, style: .continuous)
            )
        }
        .buttonStyle(.plain)
    }

    private func gameRow(_ listing: GroupedAppListing, rank: Int) -> some View {
        let package = listing.apps.first
        let installed = installedGame(for: listing)
        return HStack(spacing: 9) {
            Text("\(rank)")
                .font(.headline.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 22)
            Button { selectedGameListing = listing } label: {
                HStack(spacing: 9) {
                    gameArtwork(package?.iconURL, size: 46)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(package?.name ?? listing.bundleIdentifier)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                            .foregroundStyle(.primary)
                        Text("Version \(package?.version ?? "Unknown")")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        capabilityBadges(package)
                    }
                    Spacer(minLength: 0)
                }
            }
            .buttonStyle(.plain)
            Menu("\(listing.sourceCount) sources") {
                ForEach(listing.apps) { version in
                    Button("\(version.version) · \(sourceName(version.sourceID))") {
                        let selected = [version] + listing.apps.filter { $0.id != version.id }
                        selectedGameListing = GroupedAppListing(
                            bundleIdentifier: listing.bundleIdentifier,
                            apps: selected
                        )
                    }
                }
            }
            .font(.caption2)
            if let installed {
                Button {
                    bundleIdentifier = AppUpdateTracker.baseBundleIdentifier(for: installed)
                    selectedInstallAppID = installed.id
                    showingJITSheet = true
                } label: {
                    Image(systemName: "bolt.fill")
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("Enable JIT for \(installed.name)")
                .disabled(pairingFiles.isEmpty || isWorking)
                NavigationLink {
                    FilesView(
                        container: container,
                        initialMode: .workspace,
                        initialWorkspaceFolder: .roms
                    )
                } label: {
                    Image(systemName: "folder")
                }
                .accessibilityLabel("Open ROMs and Documents workspace")
            }
        }
        .padding(.vertical, 5)
    }

    @ViewBuilder
    private func capabilityBadges(_ package: AppPackage?) -> some View {
        if let package {
            HStack(spacing: 5) {
                ForEach(GameCatalogFilter.allCases.filter {
                    GamesCatalogResolver.supports($0, package: package)
                }) { capability in
                    Image(systemName: capability.symbol)
                        .foregroundStyle(.tint)
                        .accessibilityLabel(capability.title)
                }
            }
            .font(.caption2)
        }
    }

    private func gameArtwork(_ iconURL: URL?, size: CGFloat) -> some View {
        AsyncImage(url: iconURL) { image in
            image.resizable().scaledToFill()
        } placeholder: {
            Image(systemName: "gamecontroller.fill")
                .font(.title2)
                .foregroundStyle(.white.opacity(0.86))
                .frame(width: size, height: size)
                .background(.white.opacity(0.13), in: RoundedRectangle(cornerRadius: 14))
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func installedGame(for listing: GroupedAppListing) -> StoredLibraryApp? {
        let target = normalizedBundleID(listing.bundleIdentifier)
        return libraryApps.first { normalizedBundleID($0.bundleIdentifier) == target }
    }

    private func normalizedBundleID(_ value: String) -> String {
        value.components(separatedBy: ".clone.").first?.lowercased() ?? value.lowercased()
    }

    private func sourceName(_ sourceID: UUID?) -> String {
        sourceID.flatMap { id in sources.first(where: { $0.id == id })?.name } ?? "Repository"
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
            let installer = AFCTunnelInstaller(transport: AFCDeviceTransport())
            // `@State` cannot be captured by the escaping sendable progress closure, so
            // bridge through an actor that the view drains on the main actor.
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

    private func recordTunnelState(_ state: AFCTunnelInstallState) async {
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
