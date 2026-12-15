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
    @Environment(\.appReduceMotionEnabled) private var reduceMotionEnabled
    @Query(sort: \StoredRepoSource.name) var sources: [StoredRepoSource]
    @Query(sort: \StoredDiscoverApp.updatedAt, order: .reverse) var cachedApps: [StoredDiscoverApp]
    @Query(sort: \StoredRepoNews.date, order: .reverse) var cachedNews: [StoredRepoNews]
    @Query(sort: \StoredLibraryApp.addedAt, order: .reverse) var libraryApps: [StoredLibraryApp]

    @State var selectedCategory: DiscoverCategory = .all
    @State var selectedSourceID: UUID?
    @State var searchQuery = ""
    @State var isRefreshing = false
    @State var showingShelfPreferences = false
    @AppStorage("discover.shelfOrder") var shelfOrderStorage = DiscoverShelfKind.defaultOrderRaw
    @AppStorage("discover.hiddenShelves") var hiddenShelvesStorage = ""
    @AppStorage("discover.lastBackgroundSyncAt") var lastBackgroundSyncAt = 0.0
    @State var refreshMessage: String?
    @State var activePresentation: DiscoverPresentation?
    @State var showingLargeDownloadConfirmation = false
    @State var pendingLargePackages: [AppPackage] = []
    @State var pendingDownloadFollowUp: URL?
    @State var pendingSandboxDownloadURL: URL?
    @State var pendingSandboxDownloadID: UUID?
    @State var sandboxedBundleIdentifiers: Set<String> = []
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

    var selectedApp: GroupedAppListing? {
        get {
            guard let current = activePresentation, case .appDetail(let listing) = current else { return nil }
            return listing
        }
        nonmutating set {
            if let newValue {
                activePresentation = .appDetail(newValue)
            } else if let current = activePresentation, case .appDetail = current {
                activePresentation = nil
            }
        }
    }

    var selectedAppBinding: Binding<GroupedAppListing?> {
        Binding(get: { selectedApp }, set: { selectedApp = $0 })
    }

    var body: some View {
        storefrontContent
        .tracksTabBarScroll(for: .discover)
        .background { AppTheme.canvasBackground.ignoresSafeArea() }
        .navigationTitle("Discover")
        .toolbarTitleDisplayMode(.large)
        .toolbar(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                DiscoverSourceMenu(
                    sourceCount: sources.count,
                    healthyCount: sources.filter { SourceHealthState(source: $0) == .current }.count,
                    needsReviewCount: sources.filter { SourceHealthState(source: $0) != .current }.count,
                    isRefreshing: isRefreshing,
                    onAdd: { activeModal = .addSource },
                    onPaste: pasteSourceLinks,
                    onBulkAdd: { activeModal = .sourceTransfer },
                    onRefresh: { Task { await refreshSources() } }
                )
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    selectedSourceID = nil
                    selectedCategory = .updates
                    searchQuery = ""
                } label: {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .overlay(alignment: .topTrailing) {
                            if updateBundleIdentifiers.count > 0 {
                                Circle()
                                    .fill(.red)
                                    .frame(width: 8, height: 8)
                                    .overlay(Circle().stroke(.background, lineWidth: 1))
                                    .offset(x: 4, y: -4)
                            }
                        }
                }
                .accessibilityLabel(updateBundleIdentifiers.isEmpty
                    ? "Updates"
                    : "Updates, \(updateBundleIdentifiers.count) pending")
                .accessibilityHint("Shows apps with available updates")
                ProfileAvatarButton { container.tabs.settingsPresented = true }
            }
        }
        .animation(reduceMotionEnabled ? nil : .snappy(duration: 0.24), value: searchQuery)
        .animation(reduceMotionEnabled ? nil : .snappy(duration: 0.24), value: selectedCategory)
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
        .task {
            seedCuratedSourcesIfNeeded()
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
        .onChange(of: activePresentation?.id) { _, _ in
            guard let activePresentation, case .appDetail(let listing) = activePresentation else { return }
            recordRecentlyViewed(listing)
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
            VStack(alignment: .leading, spacing: 26) {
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
                    selection: selectedAppBinding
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
                    onRefresh: refreshSources,
                    onRequestDownloads: { requestDownloads($0) },
                    onAddSources: addSources
                )
            }
            .padding(.vertical, 16)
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
        case .appDetail(let listing):
            NavigationStack {
                AppDetailView(
                    listing: listing,
                    container: container,
                    manager: container.downloads,
                    relatedListings: allAppGroups,
                    usesCellular: cellularMonitor.isUsingCellular,
                    requestDownload: { presentQuickActions(for: $0) }
                )
            }
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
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
    case appDetail(GroupedAppListing)
    case signing(StoredLibraryApp, startsWithAppCloner: Bool, startsWithTweaks: Bool, startsWithInstall: Bool)
    case virtualSandbox(URL?)

    var id: String {
        switch self {
        case .modal(let modal): "modal-\(modal.id)"
        case .quickActions(let package, let isUpdate): "quick-\(package.id.uuidString)-\(isUpdate)"
        case .appDetail(let listing): "app-\(listing.id)"
        case .signing(let app, let startsWithAppCloner, let startsWithTweaks, let startsWithInstall):
            "sign-\(app.id.uuidString)-\(startsWithAppCloner)-\(startsWithTweaks)-\(startsWithInstall)"
        case .virtualSandbox(let archiveURL): "sandbox-\(archiveURL?.absoluteString ?? "browse")"
        }
    }
}
