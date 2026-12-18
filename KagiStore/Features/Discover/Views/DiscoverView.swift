// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import Signing
import Storage
import SwiftData
import SwiftUI

/// Discover domain entry point.
public enum DiscoverFeature {}

/// iOS storefront, editorial feed, source tools, and persistent collection shelves.
struct DiscoverView: View {
    let container: AppContainer
    @Environment(\.modelContext) var modelContext
    @Environment(\.appReduceMotionEnabled) var reduceMotionEnabled
    @Query(sort: \StoredRepoSource.name) var sources: [StoredRepoSource]
    @Query(sort: \StoredDiscoverApp.updatedAt, order: .reverse) var cachedApps: [StoredDiscoverApp]
    @Query(sort: \StoredRepoNews.date, order: .reverse) var cachedNews: [StoredRepoNews]
    @Query(sort: \StoredLibraryApp.addedAt, order: .reverse) var libraryApps: [StoredLibraryApp]

    @State var selectedCategory: DiscoverCategory = .all
    @State var selectedSourceID: UUID?
    @State var searchQuery = ""
    @State var isRefreshing = false
    @State var pendingSourceRefreshes: [UUID: StoredRepoSource] = [:]
    @State var refreshingSourceIDs: Set<UUID> = []
    @State var showingShelfPreferences = false
    @AppStorage("discover.shelfOrder") var shelfOrderStorage = DiscoverShelfKind.defaultOrderRaw
    @AppStorage("discover.hiddenShelves") var hiddenShelvesStorage = ""
    @AppStorage("discover.lastBackgroundSyncAt") var lastBackgroundSyncAt = 0.0
    @State var refreshMessage: String?
    @State var activePresentation: DiscoverPresentation?
    @State var selectedApp: GroupedAppListing?
    @State var isShowingAppDetail = false
    @State var showingLargeDownloadConfirmation = false
    @State var pendingLargePackages: [AppPackage] = []
    @State var pendingDownloadFollowUp: URL?
    @State var pendingSandboxDownloadURL: URL?
    @State var pendingSandboxDownloadID: UUID?
    @State var sandboxedBundleIdentifiers: Set<String> = []
    @State var cachedAllAppGroups: [GroupedAppListing] = []
    @State var cachedAppUpdatedDateEntries: [DiscoverPackageDateSnapshot] = []
    @State var cachedFilteredAppGroups: [GroupedAppListing] = []
    @State var cachedUpdateBundleIdentifiers: Set<String> = []
    @State var cellularMonitor = CellularDownloadMonitor()
    @AppStorage(DiscoverPreferenceStore.watchlistKey) var watchlistStorage = ""
    @AppStorage(DiscoverPreferenceStore.alertsKey) var alertsStorage = ""
    @AppStorage(DiscoverPreferenceStore.recentlyViewedKey) var recentlyViewedStorage = ""
    @AppStorage("discover.deferredWiFiPackages.v1") var wifiDeferredStorage = ""

    var wifiDeferredPackages: [AppPackage] {
        get {
            guard let data = Data(base64Encoded: wifiDeferredStorage),
                  let packages = try? JSONDecoder().decode([AppPackage].self, from: data) else {
                return []
            }
            return packages
        }
        nonmutating set {
            guard let data = try? JSONEncoder().encode(newValue) else { return }
            wifiDeferredStorage = data.base64EncodedString()
        }
    }

    var activeModal: DiscoverModal? {
        get {
            guard let current = activePresentation, case .modal(let modal) = current else { return nil }
            return modal
        }
        nonmutating set {
            if let newValue {
                activePresentation = .modal(newValue)
            } else if let current = activePresentation, case .modal = current {
                activePresentation = nil
            }
        }
    }

    var selectedAppBinding: Binding<GroupedAppListing?> {
        Binding(
            get: { selectedApp },
            set: { listing in
                selectedApp = listing
                isShowingAppDetail = listing != nil
            }
        )
    }

    func showAppDetail(_ listing: GroupedAppListing) {
        selectedApp = listing
        isShowingAppDetail = true
    }

    var body: some View {
        storefrontContent
        .tracksTabBarScroll(for: .discover)
        .background { AppTheme.canvasBackground.ignoresSafeArea() }
        .navigationTitle("Apps")
        .toolbar { discoverToolbar }
        .navigationDestination(isPresented: $isShowingAppDetail) { appDetailDestination }
        .sheet(item: $activePresentation, onDismiss: refreshSandboxedBundleIdentifiers) { presentation in
            sheetContent(for: presentation)
        }
        .sheet(isPresented: $showingShelfPreferences) {
            DiscoverShelfPreferencesSheet(order: shelfOrderStorage, hidden: hiddenShelvesStorage) { order, hidden in
                shelfOrderStorage = order
                hiddenShelvesStorage = hidden
            }
        }
        .refreshable { await refreshSources() }
        .task(id: discoverCatalogInputSignature) {
            await rebuildDiscoverGroups()
        }
        .task(id: discoverListingFilterInputSignature) {
            await rebuildDiscoverListings()
        }
        .task {
            seedCuratedSourcesIfNeeded()
            await Task.yield()
            refreshSandboxedBundleIdentifiers()
            consumeSandboxImportRequest()
            await refreshSourcesIfDue()
        }
        .onChange(of: container.tabs.sandboxImportURL) { _, _ in
            consumeSandboxImportRequest()
        }
        .onAppear { cellularMonitor.start() }
        .onChange(of: cellularMonitor.hasResolvedPath) { _, resolved in
            if resolved { Task { await refreshSourcesIfDue() } }
        }
        .onChange(of: cellularMonitor.isUsingWiFi) { _, isUsingWiFi in
            if isUsingWiFi { enqueueWiFiDeferredPackages() }
        }
        .onChange(of: container.downloads.downloads) { _, downloads in
            handlePendingSandboxDownload(downloads)
        }
        .onChange(of: selectedApp?.id) { _, _ in
            guard let selectedApp else { return }
            recordRecentlyViewed(selectedApp)
        }
        .onChange(of: isShowingAppDetail) { _, isShowing in
            if !isShowing { selectedApp = nil }
        }
        .confirmationDialog(
            cellularMonitor.isConnected
                ? "Download on Cellular or Queue for Wi-Fi?"
                : "No Internet Connection",
            isPresented: $showingLargeDownloadConfirmation,
            titleVisibility: .visible
        ) {
            Button(cellularMonitor.isConnected ? "Download on Cellular" : "Download When Connected") {
                enqueuePackages(pendingLargePackages)
            }
            Button("Queue for Wi-Fi") { deferPendingPackagesForWiFi() }
            Button("Cancel", role: .cancel) {
                pendingLargePackages = []
                pendingDownloadFollowUp = nil
                container.tabs.cancelPendingStoreInstall()
                pendingSandboxDownloadURL = nil
                pendingSandboxDownloadID = nil
            }
        } message: {
            Text(cellularMonitor.isConnected
                ? "At least one selected package is over 200 MB."
                : "The download will wait for a network connection.")
        }
        .alert("Discover", isPresented: Binding(
            get: { refreshMessage != nil },
            set: { if !$0 { refreshMessage = nil } }
        )) {
            Button("OK", role: .cancel) { refreshMessage = nil }
        } message: {
            Text(verbatim: refreshMessage ?? "")
        }
    }

    private var storefrontContent: some View {
        ScrollView {
            TabBarScrollMarker()
            LazyVStack(alignment: .leading, spacing: 20) {
                if shouldShowCachedStatus {
                    DiscoverCacheStatusView(
                        lastSyncedAt: latestSuccessfulSourceSync,
                        hasRefreshError: sources.contains(where: { $0.lastRefreshFailed == true }),
                        isOffline: cellularMonitor.hasResolvedPath && !cellularMonitor.isConnected
                    )
                }
                DiscoverHeroCarousel(
                    listings: Array(appGroups.prefix(5)),
                    sources: sources,
                    manager: container.downloads,
                    onRequestDownload: { presentQuickActions(for: $0) },
                    onRequestInstall: requestInstall,
                    onSendToContainer: installToSandbox,
                    selection: selectedAppBinding
                )
                DiscoverFiltersBar(
                    sources: discoverSources,
                    updateCount: updateBundleIdentifiers.count,
                    category: $selectedCategory,
                    sourceID: $selectedSourceID
                )
                DiscoverAppListingSection(
                    title: "New & Updated",
                    apps: Array(appGroups.prefix(8)),
                    sources: sources,
                    manager: container.downloads,
                    onRequestDownload: { presentQuickActions(for: $0) },
                    onRequestInstall: requestInstall,
                    onSendToContainer: installToSandbox,
                    selection: selectedAppBinding,
                    totalCount: appGroups.count
                )
                DiscoverRankedCharts(
                    listings: appGroups,
                    sources: sources,
                    libraryApps: libraryApps,
                    sandboxedBundleIdentifiers: sandboxedBundleIdentifiers,
                    manager: container.downloads,
                    onRequestDownload: { presentQuickActions(for: $0) },
                    onRequestInstall: requestInstall,
                    onSignWithTweaks: { signFromChart($0, withTweaks: true) },
                    onCloneSideBySide: { signFromChart($0, withTweaks: false, clone: true) },
                    onInstallToSandbox: installToSandbox,
                    onOpenSandbox: { openVirtualSandbox(with: nil) },
                    isWatchlisted: isWatchlisted,
                    toggleWatchlist: toggleWatchlist,
                    hasUpdateAlert: hasUpdateAlert,
                    toggleUpdateAlert: toggleUpdateAlert,
                    selection: selectedAppBinding
                )
                DiscoverEditorialSection(
                    items: uniqueNews,
                    listings: allAppGroups,
                    container: container,
                    manager: container.downloads,
                    usesCellular: cellularMonitor.isUsingCellular,
                    onRequestDownloads: requestDownloads
                )
                Button("Customize shelves", systemImage: "slider.horizontal.3") {
                    showingShelfPreferences = true
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.plain)
                .padding(.horizontal)
                ForEach(orderedShelves) { shelf in
                    shelfContent(for: shelf)
                }
                SourceListView(
                    sources: sources,
                    container: container,
                    onRefresh: { await refreshSources() },
                    onRequestDownloads: { requestDownloads($0) },
                    onAddSources: addSources
                )
            }
            .padding(.bottom, 8)
        }
    }

    func consumeSandboxImportRequest() {
        guard let archiveURL = container.tabs.sandboxImportURL else { return }
        container.tabs.sandboxImportURL = nil
        activePresentation = .virtualSandbox(archiveURL)
    }

    @ViewBuilder
    func sheetContent(for presentation: DiscoverPresentation) -> some View {
        switch presentation {
        case .modal(let modal):
            modalContent(for: modal)
        case .quickActions(let package, let isUpdate):
            DiscoverQuickActionsSheet(package: package, isUpdate: isUpdate) { mode in
                activePresentation = nil
                requestInstall(package, mode: mode)
            }
        case .signing(let app, let startsWithAppCloner, let startsWithTweaks, let startsWithInstall):
            SigningSheetView(
                app: app,
                container: container,
                startsWithAppCloner: startsWithAppCloner,
                startsWithTweaks: startsWithTweaks,
                startsWithInstall: startsWithInstall
            )
            .presentationDragIndicator(.visible)
        case .virtualSandbox(let archiveURL):
            NavigationStack {
                VirtualContainerListView(container: container, initialArchiveURL: archiveURL)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Done") { activePresentation = nil }
                        }
                    }
            }
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
    }
}

enum DiscoverModal: String, Identifiable {
    case sources
    case addSource
    case sourceTransfer
    case scanner
    case resolveLink
    case watchlist
    case updateAlerts

    var id: String { rawValue }
}

enum DiscoverPresentation: Identifiable {
    case modal(DiscoverModal)
    case quickActions(AppPackage, isUpdate: Bool)
    case signing(StoredLibraryApp, startsWithAppCloner: Bool, startsWithTweaks: Bool, startsWithInstall: Bool)
    case virtualSandbox(URL?)

    var id: String {
        switch self {
        case .modal(let modal): "modal-\(modal.id)"
        case .quickActions(let package, let isUpdate): "quick-\(package.id.uuidString)-\(isUpdate)"
        case .signing(let app, let startsWithAppCloner, let startsWithTweaks, let startsWithInstall):
            "sign-\(app.id.uuidString)-\(startsWithAppCloner)-\(startsWithTweaks)-\(startsWithInstall)"
        case .virtualSandbox(let archiveURL): "sandbox-\(archiveURL?.absoluteString ?? "browse")"
        }
    }
}
