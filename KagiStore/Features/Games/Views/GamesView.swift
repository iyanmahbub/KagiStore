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
    @Environment(\.appReduceMotionEnabled) private var reduceMotion
    @Query(sort: \StoredLibraryApp.addedAt, order: .reverse) var libraryApps: [StoredLibraryApp]
    @Query(sort: \StoredDiscoverApp.updatedAt, order: .reverse) var cachedApps: [StoredDiscoverApp]
    @Query(sort: \StoredRepoSource.name) var sources: [StoredRepoSource]
    @State private var selectedGameFilters: Set<GameCatalogFilter> = []
    @State private var selectedGameCategory: GameBrowseCategory = .all
    @State private var selectedSourceListing: GroupedAppListing?
    @State private var assignedJITBundles: Set<String> = []
    @State private var selectedGameListing: GroupedAppListing?
    @Namespace private var productZoom
    @State private var selectedChartPage = 0
    @State private var gameListings: [GroupedAppListing] = []
    @State private var chartPages: [(title: String, subtitle: String, listings: [GroupedAppListing])] = []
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
        attachGameLifecycle(to: attachGameSheets(to: gameStorefrontList))
    }

    private var gameStorefrontList: some View {
        List {
            if !gameListings.isEmpty {
                Section {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 12) {
                            ForEach(Array(gameListings.prefix(6))) { listing in
                                if let package = listing.apps.first {
                                    StorefrontHeroCard(package: package, eyebrow: "Games & emulators") {
                                        withAnimation(reduceMotion ? nil : .snappy(duration: 0.24)) {
                                            selectedGameListing = listing
                                        }
                                        AppHaptics.buttonTap()
                                    }
                                    .containerRelativeFrame(.horizontal, count: 1, spacing: 12)
                                    .storefrontTransitionSource(id: listing.id, in: productZoom)
                                    .contextMenu { gameGetActions(for: listing) }
                                }
                            }
                        }
                        .scrollTargetLayout()
                    }
                    .scrollTargetBehavior(.viewAligned)
                    .scrollClipDisabledIfAvailable()
                } header: {
                    Text("Featured")
                }
            }
            storefrontCategorySection
            StorefrontShelfSection(
                title: "Widely Available",
                subtitle: "Listed by more of your game sources",
                listings: gameListings.sorted {
                    if $0.sourceCount != $1.sourceCount { return $0.sourceCount > $1.sourceCount }
                    return $0.bundleIdentifier.localizedStandardCompare($1.bundleIdentifier) == .orderedAscending
                },
                open: openGameListing,
                download: queueGamePackage,
                send: sendGamePackage,
                choose: { selectedSourceListing = $0 },
                namespace: productZoom
            )
            StorefrontShelfSection(
                title: "Recently Updated",
                listings: gameListings.sorted {
                    ($0.apps.compactMap(\.releaseDate).max() ?? .distantPast)
                        > ($1.apps.compactMap(\.releaseDate).max() ?? .distantPast)
                },
                open: openGameListing,
                download: queueGamePackage,
                send: sendGamePackage,
                choose: { selectedSourceListing = $0 },
                namespace: productZoom
            )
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
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }

    private func attachGameSheets<Content: View>(to content: Content) -> some View {
        content
            .navigationTitle("Games")
            .sheet(isPresented: $showingPairingImporter) {
                PairingImportSheet(onPick: importPairingFile)
            }
            .navigationDestination(item: $selectedGameListing) { listing in
                AppDetailView(listing: listing, container: container, manager: container.downloads)
                    .modifier(StorefrontZoomNavigation(sourceID: listing.id, namespace: productZoom))
            }
            .sheet(item: $selectedSourceListing) { listing in
                GameSourcesPickerSheet(
                    listing: listing,
                    sourceNames: Dictionary(uniqueKeysWithValues: sources.map { ($0.id, $0.name) })
                ) { package in
                    selectedGameListing = GroupedAppListing(
                        bundleIdentifier: listing.bundleIdentifier,
                        apps: [package] + listing.apps.filter { $0.id != package.id }
                    )
                }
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
    }

    private func attachGameLifecycle<Content: View>(to content: Content) -> some View {
        content
            .task {
                await Task.yield()
                await refreshPairingFiles()
                await refreshAssignedJITScripts()
            }
            .task(id: gameCatalogInputRevision) {
                let visibleSourceIDs = Set(sources.filter { $0.isHiddenFromDiscover != true }.map(\.id))
                let packages = cachedApps
                    .filter { visibleSourceIDs.contains($0.sourceID) }
                    .map(\.storefrontPackage)
                let filters = selectedGameFilters
                let category = selectedGameCategory
                let computationTask = Task.detached(priority: .utility) {
                    guard !Task.isCancelled else {
                        return ([GroupedAppListing](), [GroupedAppListing](), [GroupedAppListing]())
                    }
                    let listings = GamesCatalogResolver.resolve(packages: packages, filters: filters, category: category)
                    guard !Task.isCancelled else {
                        return ([GroupedAppListing](), [GroupedAppListing](), [GroupedAppListing]())
                    }
                    let top = listings.sorted { left, right in
                        if left.sourceCount != right.sourceCount { return left.sourceCount > right.sourceCount }
                        return left.bundleIdentifier.localizedStandardCompare(right.bundleIdentifier) == .orderedAscending
                    }
                    let recent = listings.sorted { left, right in
                        let leftDate = left.apps.compactMap(\.releaseDate).max() ?? .distantPast
                        let rightDate = right.apps.compactMap(\.releaseDate).max() ?? .distantPast
                        if leftDate != rightDate { return leftDate > rightDate }
                        return left.bundleIdentifier.localizedStandardCompare(right.bundleIdentifier) == .orderedAscending
                    }
                    return (listings, top, recent)
                }
                let computed = await withTaskCancellationHandler {
                    await computationTask.value
                } onCancel: {
                    computationTask.cancel()
                }
                guard !Task.isCancelled else { return }
                gameListings = computed.0
                chartPages = [
                    ("Widely Available", "Listed by more of your game sources", computed.1),
                    ("Recently Updated", "Sorted by source-reported release date", computed.2)
                ]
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

    private var visibleGamePackages: [AppPackage] {
        let enabledSourceIDs = Set(sources.filter { $0.isHiddenFromDiscover != true }.map(\.id))
        return cachedApps.filter { enabledSourceIDs.contains($0.sourceID) }.map(\.storefrontPackage)
    }

    private var populatedGameCategories: [GameBrowseCategory] {
        GameBrowseCategory.allCases.filter { category in
            !GamesCatalogResolver.resolve(packages: visibleGamePackages, filters: selectedGameFilters, category: category).isEmpty
        }
    }

    private var storefrontCategorySection: some View {
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(populatedGameCategories) { category in
                        StorefrontFilterChip(category.title, isSelected: selectedGameCategory == category) {
                            selectedGameCategory = category
                        }
                    }
                }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(GameCatalogFilter.allCases) { filter in
                        StorefrontFilterChip(
                            filter.title,
                            isSelected: selectedGameFilters.contains(filter),
                            systemImage: filter.symbol
                        ) {
                            if selectedGameFilters.contains(filter) {
                                selectedGameFilters.remove(filter)
                            } else {
                                selectedGameFilters.insert(filter)
                            }
                        }
                    }
                }
            }
        } header: {
            Text("Browse Games")
        }
    }

    private func openGameListing(_ listing: GroupedAppListing) {
        selectedGameListing = listing
    }

    private func queueGamePackage(_ package: AppPackage) {
        guard package.requiresPatreon != true, let url = package.downloadURL else { return }
        _ = container.downloads.enqueue(
            name: package.name,
            from: url,
            expectedBytes: package.fileSizeBytes,
            expectedSHA256: package.sha256
        )
        container.tabs.requestStoreInstall(for: package.bundleIdentifier)
    }

    private func sendGamePackage(_ package: AppPackage) {
        guard package.requiresPatreon != true, let url = package.downloadURL else { return }
        container.tabs.requestSandboxImport(url)
        container.tabs.select(.discover)
    }

    private var gameCatalogInputRevision: Int {
        var hasher = Hasher()
        for app in cachedApps {
            hasher.combine(app.id)
            hasher.combine(app.sourceID)
            hasher.combine(app.updatedAt)
            hasher.combine(app.name)
            hasher.combine(app.bundleIdentifier)
            hasher.combine(app.version)
            hasher.combine(app.category)
            hasher.combine(app.appDescription)
            hasher.combine(app.capabilities)
            hasher.combine(app.isFreeAccountCompatible)
            hasher.combine(app.releaseDate)
        }
        for source in sources {
            hasher.combine(source.id)
            hasher.combine(source.isHiddenFromDiscover == true)
        }
        hasher.combine(selectedGameCategory.rawValue)
        for filter in selectedGameFilters.map(\.rawValue).sorted() { hasher.combine(filter) }
        return hasher.finalize()
    }

    @MainActor
    private func refreshAssignedJITScripts() async {
        let storeDirectory = container.jitScriptStoreDirectory
        let bundleIdentifiers = Set(libraryApps.map(\.bundleIdentifier))
        let scanTask = Task.detached(priority: .utility) {
            guard let store = try? JITScriptStore(directory: storeDirectory) else { return Set<String>() }
            var matches = Set<String>()
            for bundleIdentifier in bundleIdentifiers {
                guard !Task.isCancelled,
                      let script = try? await store.assignedScript(for: bundleIdentifier),
                      script.record.fileName.lowercased().hasSuffix(".js") else { continue }
                matches.insert(bundleIdentifier)
            }
            return matches
        }
        let assigned = await withTaskCancellationHandler {
            await scanTask.value
        } onCancel: {
            scanTask.cancel()
        }
        guard !Task.isCancelled else { return }
        assignedJITBundles = assigned
    }

    private var gameFilterSection: some View {
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    ForEach(GameBrowseCategory.allCases) { category in
                        Button(category.title) { selectedGameCategory = category }
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(selectedGameCategory == category ? Color.accentColor.opacity(0.18) : Color.clear, in: Capsule())
                            .overlay(Capsule().strokeBorder(Color.secondary.opacity(0.2)))
                    }
                }
            }
            .scrollClipDisabled()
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
        } header: {
            Text("Browse & Filter")
        }
    }

    private var gameChartsSection: some View {
        Section {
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
                            VStack(alignment: .leading, spacing: 3) {
                                Text(page.element.title)
                                    .font(.headline)
                                Text(page.element.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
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
        } header: {
            Text("Explore Games")
        }
    }

    private struct StorefrontShelfSection: View {
        let title: String
        var subtitle: String? = nil
        let listings: [GroupedAppListing]
        let open: (GroupedAppListing) -> Void
        let download: (AppPackage) -> Void
        let send: (AppPackage) -> Void
        let choose: (GroupedAppListing) -> Void
        let namespace: Namespace.ID

        var body: some View {
            Section {
                if listings.isEmpty {
                    Text("No matching games in your enabled sources.")
                        .font(.subheadline).foregroundStyle(.secondary)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 10) {
                            ForEach(Array(stride(from: 0, to: min(listings.count, 18), by: 3)), id: \.self) { start in
                                VStack(spacing: 9) {
                                    ForEach(listings[start..<min(start + 3, min(listings.count, 18))]) { listing in
                                        if let package = listing.apps.first {
                                            Button { open(listing) } label: {
                                                HStack(spacing: 9) {
                                                    StorefrontAppIcon(url: package.iconURL, seed: package.bundleIdentifier, size: 44)
                                                    VStack(alignment: .leading, spacing: 3) {
                                                        Text(package.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                                                        Text("Version \(package.version)").font(.caption).foregroundStyle(.secondary)
                                                    }
                                                    Spacer(minLength: 0)
                                                }
                                                .padding(9).frame(width: 270, alignment: .leading)
                                                .background(StorefrontStyle.surface())
                                            }
                                            .buttonStyle(.plain)
                                            .storefrontTransitionSource(id: listing.id, in: namespace)
                                            .contextMenu {
                                                Button("Download & Sign", systemImage: "signature") { download(package) }
                                                    .disabled(package.downloadURL == nil || package.requiresPatreon == true)
                                                Button("Send to Container", systemImage: "shippingbox") { send(package) }
                                                    .disabled(package.downloadURL == nil || package.requiresPatreon == true)
                                                Button("Choose Version / Source", systemImage: "list.bullet.rectangle") { choose(listing) }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                        .scrollTargetLayout()
                    }
                    .scrollTargetBehavior(.viewAligned)
                    .scrollClipDisabledIfAvailable()
                }
            } header: {
                StorefrontSectionTitle(title: title, subtitle: subtitle)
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
                    Text("FEATURED FROM YOUR SOURCES")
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
        .contextMenu { gameGetActions(for: listing) }
    }

    @ViewBuilder
    private func gameGetActions(for listing: GroupedAppListing) -> some View {
        let package = listing.apps.first
        let validURL: URL? = {
            guard let url = package?.downloadURL,
                  !url.isFileURL,
                  ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                  url.host != nil else { return nil }
            return url
        }()
        Button("Download & Sign", systemImage: "signature") {
            guard let package, validURL != nil else { return }
            queueGamePackage(package)
        }
        .disabled(package == nil || validURL == nil || package?.requiresPatreon == true)
        Button("Send to Container", systemImage: "shippingbox") {
            guard let package, validURL != nil else { return }
            sendGamePackage(package)
        }
        .disabled(package == nil || validURL == nil || package?.requiresPatreon == true)
        Button("Choose Version / Source", systemImage: "list.bullet.rectangle") {
            selectedSourceListing = listing
        }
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
            Button {
                selectedSourceListing = listing
            } label: {
                Label(listing.availabilityDescription, systemImage: "square.stack.3d.up")
                    .font(.caption2.weight(.medium))
                    .lineLimit(1)
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
            .accessibilityHint("Choose which enabled repository version to view")
            if let installed {
                if assignedJITBundles.contains(installed.bundleIdentifier) {
                    Button {
                        Task { await launchAssignedJIT(for: installed) }
                    } label: {
                        Label("JIT", systemImage: "bolt.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.mini)
                    .tint(.purple)
                    .accessibilityLabel("Launch \(installed.name) with assigned JavaScript JIT script")
                }
                installedGameControls(for: installed)
            }
        }
        .padding(.vertical, 5)
        .contextMenu { gameGetActions(for: listing) }
    }

    @MainActor
    private func launchAssignedJIT(for app: StoredLibraryApp) async {
        do {
            try await container.launchAppWithJIT(bundleIdentifier: app.bundleIdentifier)
            statusMessage = "JIT enabled and launch requested for \(app.name)."
        } catch {
            statusMessage = "Could not launch \(app.name) with assigned JIT script: \(error.localizedDescription)"
        }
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
        DownsampledRemoteImage(url: iconURL, pixelSize: CGSize(width: size, height: size)) { image in
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "gamecontroller.fill")
                    .font(.title2)
                    .foregroundStyle(.white.opacity(0.86))
                    .frame(width: size, height: size)
                    .background(.white.opacity(0.13), in: RoundedRectangle(cornerRadius: 14))
            }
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

}
