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
    @Query(sort: \StoredRepoSource.name) var sources: [StoredRepoSource]
    @Query(sort: \StoredDiscoverApp.updatedAt, order: .reverse) var cachedApps: [StoredDiscoverApp]
    @Query(sort: \StoredRepoNews.date, order: .reverse) var cachedNews: [StoredRepoNews]
    @Query(sort: \StoredLibraryApp.addedAt, order: .reverse) var libraryApps: [StoredLibraryApp]

    @State var selectedCategory: DiscoverCategory = .all
    @State var selectedSourceID: UUID?
    @State var isRefreshing = false
    @State var refreshMessage: String?
    @State var activePresentation: DiscoverPresentation?
    @State var isHeaderCollapsed = false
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
        .coordinateSpace(name: DiscoverCollapseCoordinateSpace.name)
        .onPreferenceChange(DiscoverCollapseOffsetKey.self) { offset in
            isHeaderCollapsed = offset > 48
        }
        .tracksTabBarScroll(for: .discover)
        .background(AppTheme.backgroundGradient.ignoresSafeArea())
        .navigationTitle(isHeaderCollapsed ? "Discover" : "")
        .navigationBarTitleDisplayMode(.inline)
        .animation(.snappy(duration: 0.24), value: isHeaderCollapsed)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                activeQueuePill
            }
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: 8) {
                    addMenu
                    DiscoverIdentityMenu(onOpenCertificates: openIdentitySettings)
                }
            }
        }
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarBackground(.bar, for: .navigationBar)
        .sheet(item: $activePresentation, onDismiss: refreshSandboxedBundleIdentifiers) { presentation in
            sheetContent(for: presentation)
        }
        .refreshable { await refreshSources() }
        .task {
            seedCuratedSourcesIfNeeded()
            refreshSandboxedBundleIdentifiers()
            consumeSandboxImportRequest()
        }
        .onChange(of: container.tabs.sandboxImportURL) { _, _ in
            consumeSandboxImportRequest()
        }
        .onAppear { cellularMonitor.start() }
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
            DiscoverCollapseMarker()
            VStack(alignment: .leading, spacing: 26) {
                storefrontHeader
                if !watchlistListings.isEmpty {
                    DiscoverAppShelf(
                        title: "Watchlist",
                        listings: watchlistListings,
                        sources: sources,
                        manager: container.downloads,
                        onRequestDownload: { requestDownloads([$0]) },
                        selection: selectedAppBinding
                    )
                }
                if !updateAlertListings.isEmpty {
                    DiscoverAppShelf(
                        title: "Update Alerts",
                        listings: updateAlertListings,
                        sources: sources,
                        manager: container.downloads,
                        onRequestDownload: { requestDownloads([$0]) },
                        selection: selectedAppBinding
                    )
                }
                if !recentlyViewedListings.isEmpty {
                    DiscoverAppShelf(
                        title: "Recently Viewed",
                        listings: recentlyViewedListings,
                        sources: sources,
                        manager: container.downloads,
                        onRequestDownload: { requestDownloads([$0]) },
                        selection: selectedAppBinding
                    )
                }
                DiscoverEditorialSection(
                    items: uniqueNews,
                    listings: allAppGroups,
                    container: container,
                    manager: container.downloads,
                    usesCellular: cellularMonitor.isUsingCellular,
                    onRequestDownloads: requestDownloads
                )
                DiscoverHeroCarousel(
                    listings: Array(appGroups.prefix(5)),
                    sources: sources,
                    manager: container.downloads,
                    onRequestDownload: { requestDownloads([$0]) },
                    selection: selectedAppBinding
                )
                DiscoverFiltersBar(
                    sources: discoverSources,
                    updateCount: updateBundleIdentifiers.count,
                    category: $selectedCategory,
                    sourceID: $selectedSourceID
                )
                DiscoverRankedCharts(
                    listings: appGroups,
                    sources: sources,
                    libraryApps: libraryApps,
                    sandboxedBundleIdentifiers: sandboxedBundleIdentifiers,
                    manager: container.downloads,
                    onRequestDownload: { requestDownloads([$0]) },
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
                DiscoverAppListingSection(
                    title: selectedCategory == .updates ? "Available Updates" : "New & Updated",
                    apps: Array(appGroups.prefix(8)),
                    sources: sources,
                    manager: container.downloads,
                    onRequestDownload: { requestDownloads([$0]) },
                    selection: selectedAppBinding
                )
                if !recentlyAddedListings.isEmpty {
                    DiscoverAppListingSection(
                        title: "Recently Added",
                        apps: recentlyAddedListings,
                        sources: sources,
                        manager: container.downloads,
                        onRequestDownload: { requestDownloads([$0]) },
                        selection: selectedAppBinding
                    )
                }
                SourceListView(
                    sources: sources,
                    container: container,
                    onRefresh: refreshSources,
                    onRequestDownloads: { requestDownloads($0) }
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
        case .appDetail(let listing):
            NavigationStack {
                AppDetailView(
                    listing: listing,
                    container: container,
                    manager: container.downloads,
                    relatedListings: allAppGroups,
                    usesCellular: cellularMonitor.isUsingCellular,
                    requestDownload: { package in requestDownloads([package]) }
                )
            }
            .presentationDragIndicator(.visible)
        case .signing(let app, let startsWithAppCloner, let startsWithTweaks):
            SigningSheetView(
                app: app,
                container: container,
                startsWithAppCloner: startsWithAppCloner,
                startsWithTweaks: startsWithTweaks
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
    case scanner
    case resolveLink
    case watchlist
    case updateAlerts

    var id: String { rawValue }
}

enum DiscoverPresentation: Identifiable {
    case modal(DiscoverModal)
    case appDetail(GroupedAppListing)
    case signing(StoredLibraryApp, startsWithAppCloner: Bool, startsWithTweaks: Bool)
    case virtualSandbox(URL?)

    var id: String {
        switch self {
        case .modal(let modal): "modal-\(modal.id)"
        case .appDetail(let listing): "app-\(listing.id)"
        case .signing(let app, let startsWithAppCloner, let startsWithTweaks):
            "sign-\(app.id.uuidString)-\(startsWithAppCloner)-\(startsWithTweaks)"
        case .virtualSandbox(let archiveURL): "sandbox-\(archiveURL?.absoluteString ?? "browse")"
        }
    }
}

enum DiscoverCollapseCoordinateSpace {
    static let name = "discover.storefront.scroll"
}

private struct DiscoverCollapseOffsetKey: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

private struct DiscoverCollapseMarker: View {
    var body: some View {
        GeometryReader { proxy in
            Color.clear.preference(
                key: DiscoverCollapseOffsetKey.self,
                value: max(0, -proxy.frame(in: .named(DiscoverCollapseCoordinateSpace.name)).minY)
            )
        }
        .frame(height: 0)
        .accessibilityHidden(true)
    }
}
