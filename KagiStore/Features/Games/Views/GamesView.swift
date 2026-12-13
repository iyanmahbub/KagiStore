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
struct GamesView: View { // swiftlint:disable:this type_body_length
    let container: AppContainer

    @Environment(\.openURL) var openURL
    @Query(sort: \StoredLibraryApp.addedAt, order: .reverse) var libraryApps: [StoredLibraryApp]
    @Query(sort: \StoredDiscoverApp.updatedAt, order: .reverse) var cachedApps: [StoredDiscoverApp]
    @Query(sort: \StoredRepoSource.name) var sources: [StoredRepoSource]
    @State private var selectedGameFilters: Set<GameCatalogFilter> = []
    @State private var selectedGameListing: GroupedAppListing?
    @State private var selectedChartPage = 0
    @State var pairingFiles: [URL] = []
    @State var selectedPairingFileURL: URL?
    @State var bundleIdentifier = ""
    @State var ipaURLText = ""
    @State var appContainerTarget = AppContainerHost.primary
    @State var showingPairingImporter = false
    @State var isWorking = false
    @State var statusMessage: String?
    @State var lastSession: JITDebuggerClient.Session?
    @State var selectedInstallAppID: UUID?
    @State var tunnelInstallState: AFCTunnelInstallState?
    @State var showingJITSheet = false
    @State var showingDiagnosticLog = false
    @State var diagnosticEventID: UUID?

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
            sourceSelectionMenu(for: listing)
            if let installed { installedGameControls(for: installed) }
        }
        .padding(.vertical, 5)
    }

    private func sourceSelectionMenu(for listing: GroupedAppListing) -> some View {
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
    }

    private func installedGameControls(for app: StoredLibraryApp) -> some View {
        Group {
            Button {
                bundleIdentifier = AppUpdateTracker.baseBundleIdentifier(for: app)
                selectedInstallAppID = app.id
                showingJITSheet = true
            } label: {
                Image(systemName: "bolt.fill")
            }
            .buttonStyle(.bordered)
            .accessibilityLabel("Enable JIT for \(app.name)")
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
}
