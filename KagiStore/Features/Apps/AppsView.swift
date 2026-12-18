// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import Storage
import SwiftData
import SwiftUI

struct AppsView: View {
    let container: AppContainer
    @Environment(\.appReduceMotionEnabled) private var reduceMotion

    @Query(sort: \StoredDiscoverApp.updatedAt, order: .reverse) private var cachedApps: [StoredDiscoverApp]
    @Query(sort: \StoredRepoSource.name) private var sources: [StoredRepoSource]
    @AppStorage(DiscoverPreferenceStore.recentlyViewedKey) private var recentlyViewedStorage = ""
    @State private var selectedCategory = "All"
    @State private var selectedListing: GroupedAppListing?
    @State private var containerImportURL: URL?
    @State private var isShowingContainerImport = false
    @State private var pendingSandboxDownloadURL: URL?
    @State private var statusMessage: String?
    @State private var statusTitle = "Send to Container"
    @State private var isRefreshingCatalog = false
    @State private var catalogProjection = StorefrontCatalogProjection.empty
    @Namespace private var productZoom

    private var catalogInputRevision: Int {
        var hasher = Hasher()
        for app in cachedApps {
            hasher.combine(app.id)
            hasher.combine(app.sourceID)
            hasher.combine(app.updatedAt)
        }
        for source in sources {
            hasher.combine(source.id)
            hasher.combine(source.isHiddenFromDiscover == true)
        }
        return hasher.finalize()
    }

    private var listings: [GroupedAppListing] { catalogProjection.listings }

    private var categories: [String] { catalogProjection.categories }

    private var filteredListings: [GroupedAppListing] {
        guard selectedCategory != "All" else { return catalogProjection.listings }
        return catalogProjection.listings.filter {
            $0.apps.contains { $0.category?.localizedCaseInsensitiveCompare(selectedCategory) == .orderedSame }
        }
    }

    private var featuredListings: [GroupedAppListing] {
        Array(catalogProjection.recent.filter { listingMatchesSelectedCategory($0) }.prefix(6))
    }

    private var popularListings: [GroupedAppListing] {
        Array(catalogProjection.popular.filter { listingMatchesSelectedCategory($0) }.prefix(18))
    }

    private func listingMatchesSelectedCategory(_ listing: GroupedAppListing) -> Bool {
        selectedCategory == "All"
            || listing.apps.contains { $0.category?.localizedCaseInsensitiveCompare(selectedCategory) == .orderedSame }
    }

    private var recentlyViewedListings: [GroupedAppListing] {
        let index = Dictionary(uniqueKeysWithValues: filteredListings.map {
            ($0.bundleIdentifier.lowercased(), $0)
        })
        return DiscoverPreferenceStore.identifiers(from: recentlyViewedStorage).compactMap { index[$0] }
    }

    var body: some View {
        StorefrontScreen {
            if !sources.isEmpty {
                catalogCacheStatus
            }
            if !categories.isEmpty {
                categoryPicker
            }
            if !featuredListings.isEmpty {
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 12) {
                        ForEach(featuredListings) { listing in
                            if let package = listing.apps.first {
                                StorefrontHeroCard(package: package, eyebrow: "Featured release") {
                                    openProductPage(for: listing)
                                }
                                .containerRelativeFrame(.horizontal, count: 1, spacing: 12)
                                .storefrontTransitionSource(id: listing.id, in: productZoom)
                                .accessibilityIdentifier("apps-featured-product")
                            }
                        }
                    }
                    .scrollTargetLayout()
                }
                .scrollTargetBehavior(.viewAligned)
                .scrollClipDisabledIfAvailable()
            }
            StorefrontHorizontalShelf(
                title: "Widely Available",
                subtitle: "Listed by more of your sources",
                listings: popularListings,
                open: openProductPage,
                onGet: { enqueueArchive($0, installAfterDownload: true) },
                onOpenInstalled: openInstalledApp
            )
            StorefrontHorizontalShelf(
                title: "Recently Updated",
                listings: featuredListings,
                open: openProductPage,
                onGet: { enqueueArchive($0, installAfterDownload: true) },
                onOpenInstalled: openInstalledApp
            )
            StorefrontHorizontalShelf(
                title: "Recently Viewed",
                listings: recentlyViewedListings,
                open: openProductPage,
                onGet: { enqueueArchive($0, installAfterDownload: true) },
                onOpenInstalled: openInstalledApp
            )
            catalogListingSection
        }
        .task(id: catalogInputRevision) {
            await rebuildCatalogProjection()
        }
        .refreshable { await refreshCatalog() }
        .navigationTitle("Apps")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    Task { await refreshCatalog() }
                } label: {
                    if isRefreshingCatalog {
                        ProgressView()
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .disabled(isRefreshingCatalog || sources.isEmpty)
                .accessibilityLabel("Refresh app catalog")
            }
        }
        .navigationDestination(item: $selectedListing) { listing in
            AppDetailView(
                listing: listing,
                container: container,
                manager: container.downloads,
                relatedListings: listings,
                requestDownload: { package in enqueueArchive(package, installAfterDownload: false) },
                requestInstall: { package, mode in
                    enqueueArchive(package, installAfterDownload: mode == .downloadSignAndInstall)
                }
            )
            .modifier(StorefrontZoomNavigation(sourceID: listing.id, namespace: productZoom))
        }
        .sheet(isPresented: $isShowingContainerImport, onDismiss: { containerImportURL = nil }) {
            NavigationStack {
                VirtualContainerListView(container: container, initialArchiveURL: containerImportURL)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Done") { isShowingContainerImport = false }
                        }
                    }
            }
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
        .onAppear(perform: consumeContainerImport)
        .onChange(of: container.tabs.sandboxImportURL) { _, _ in consumeContainerImport() }
        .onChange(of: container.downloads.downloads) { _, downloads in handlePendingSandboxDownload(downloads) }
        .alert(Text(statusTitle), isPresented: Binding(
            get: { statusMessage != nil },
            set: { if !$0 { statusMessage = nil } }
        )) {
            Button("OK", role: .cancel) { statusMessage = nil }
        } message: {
            Text(statusMessage ?? "")
        }
        .onChange(of: categories) { _, updatedCategories in
            if selectedCategory != "All" && !updatedCategories.contains(selectedCategory) {
                selectedCategory = "All"
            }
        }
    }

    @MainActor
    private func rebuildCatalogProjection() async {
        let enabledSourceIDs = Set(sources.filter { $0.isHiddenFromDiscover != true }.map(\.id))
        let packages = cachedApps
            .filter { enabledSourceIDs.contains($0.sourceID) }
            .map(\.storefrontPackage)
        let projectionTask = Task.detached(priority: .utility) {
            StorefrontCatalogProjector.project(packages)
        }
        let projection = await withTaskCancellationHandler {
            await projectionTask.value
        } onCancel: {
            projectionTask.cancel()
        }
        guard !Task.isCancelled else { return }
        catalogProjection = projection
    }

    private var latestSuccessfulRefresh: Date? {
        sources.compactMap { source in
            source.lastRefreshedAt == .distantPast ? nil : source.lastRefreshedAt
        }.max()
    }

    private var catalogStatusText: String {
        if sources.contains(where: { $0.lastRefreshFailed == true }) {
            return "Some sources failed to refresh · cached apps remain available"
        }
        if let latestSuccessfulRefresh {
            return "Catalog updated \(latestSuccessfulRefresh.formatted(date: .abbreviated, time: .shortened))"
        }
        return "Cached catalog · pull to refresh"
    }

    private var catalogCacheStatus: some View {
        let hasRefreshFailures = sources.contains { $0.lastRefreshFailed == true }
        return HStack(spacing: 7) {
            Image(systemName: hasRefreshFailures ? "exclamationmark.arrow.circlepath" : "checkmark.icloud")
                .foregroundStyle(hasRefreshFailures ? Color.orange : Color.secondary)
            Text(catalogStatusText)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var catalogListingSection: some View {
        if !filteredListings.isEmpty {
            LazyVStack(alignment: .leading, spacing: 12) {
                StorefrontSectionTitle(title: "All Apps", subtitle: "\(filteredListings.count) apps from your sources")
                ForEach(filteredListings) { listing in
                    if let package = listing.apps.first {
                        StorefrontAppRow(
                            package: package,
                            sourceCount: listing.sourceCount,
                            onOpen: { openProductPage(for: listing) },
                            onOpenInstalled: { openInstalledApp(package) },
                            onDownloadAndSign: { download(package) },
                            onSendToContainer: { sendToContainer(package) },
                            onChooseVersion: { openProductPage(for: listing) }
                        )
                        .storefrontTransitionSource(id: listing.id, in: productZoom)
                    }
                }
            }
        } else if sources.isEmpty {
            ContentUnavailableView {
                Label("Add Sources to Discover Apps", systemImage: "antenna.radiowaves.left.and.right")
            } description: {
                Text("Choose trusted repository feeds to build your catalog and start sideloading.")
            } actions: {
                Button("Add a Source", systemImage: "plus") {
                    container.tabs.sourcesPresented = true
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(.vertical, 28)
        } else {
            ContentUnavailableView(
                "No apps in this category",
                systemImage: "square.stack.3d.up",
                description: Text("Refresh your sources or choose another category.")
            )
            .padding(.vertical, 28)
        }
    }

    private var categoryPicker: some View {
        VStack(alignment: .leading, spacing: 10) {
            StorefrontSectionTitle(title: "Browse Categories")
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(["All"] + categories, id: \.self) { category in
                        StorefrontFilterChip(category, isSelected: selectedCategory == category) {
                            selectedCategory = category
                        }
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned)
            .scrollClipDisabledIfAvailable()
        }
    }

    @MainActor
    private func refreshCatalog() async {
        guard !isRefreshingCatalog, !sources.isEmpty else { return }
        isRefreshingCatalog = true
        defer { isRefreshingCatalog = false }
        statusTitle = "Catalog Refresh"
        do {
            statusMessage = try await container.performAutomation(.checkRepositoryUpdates)
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    private func openProductPage(for listing: GroupedAppListing) {
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.24)) {
            selectedListing = listing
        }
        AppHaptics.buttonTap()
    }

    private func openInstalledApp(_ package: AppPackage) {
        Task { @MainActor in
            let didOpen = await container.installationCoordinator.openApp(bundleIdentifier: package.bundleIdentifier)
            if !didOpen {
                ConfirmedInstallationRegistry.remove(package.bundleIdentifier)
                container.tabs.select(.library)
            }
        }
    }

    private func download(_ package: AppPackage) {
        enqueueArchive(package, installAfterDownload: true)
    }

    private func enqueueArchive(_ package: AppPackage, installAfterDownload: Bool) {
        guard package.requiresPatreon != true,
              let url = package.downloadURL,
              ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
              url.host != nil else { return }
        _ = container.downloads.enqueue(
            name: package.name,
            from: url,
            expectedBytes: package.fileSizeBytes,
            expectedSHA256: package.sha256
        )
        if installAfterDownload {
            container.tabs.requestStoreInstall(for: package.bundleIdentifier)
        } else {
            container.tabs.select(.library)
        }
    }

    private func sendToContainer(_ package: AppPackage) {
        guard package.requiresPatreon != true, let url = package.downloadURL else { return }
        if url.isFileURL {
            guard FileManager.default.fileExists(atPath: url.path) else {
                statusTitle = "Send to Container"
                statusMessage = "The local app archive is no longer available."
                return
            }
            openContainerImport(at: url)
            return
        }
        guard ["https", "http"].contains(url.scheme?.lowercased() ?? ""), url.host != nil else { return }
        if let completed = container.downloads.downloads.first(where: {
            $0.remoteURL == url && $0.status == .completed
        }), let archiveURL = completed.localURL {
            openContainerImport(at: archiveURL)
            return
        }
        pendingSandboxDownloadURL = url
        if let active = container.downloads.downloads.first(where: {
            $0.remoteURL == url && $0.status != .failed
        }) {
            if active.status == .paused { container.downloads.resume(active.id) }
            handlePendingSandboxDownload(container.downloads.downloads)
            return
        }
        _ = container.downloads.enqueue(
            name: package.name,
            from: url,
            expectedBytes: package.fileSizeBytes,
            expectedSHA256: package.sha256
        )
    }

    private func handlePendingSandboxDownload(_ downloads: [ManagedDownload]) {
        guard let url = pendingSandboxDownloadURL,
              let transfer = downloads.first(where: { $0.remoteURL == url }) else { return }
        if transfer.status == .completed, let archiveURL = transfer.localURL {
            pendingSandboxDownloadURL = nil
            openContainerImport(at: archiveURL)
        } else if transfer.status == .failed {
            pendingSandboxDownloadURL = nil
            statusTitle = "Send to Container"
            statusMessage = "The app archive could not be downloaded. Open Downloads for details."
        }
    }

    private func openContainerImport(at url: URL) {
        container.tabs.requestSandboxImport(url)
        container.tabs.select(.discover)
    }

    private func consumeContainerImport() {
        guard let url = container.tabs.sandboxImportURL else { return }
        container.tabs.sandboxImportURL = nil
        if url.isFileURL {
            containerImportURL = url
            isShowingContainerImport = true
        } else if let package = listings.lazy.flatMap(\.apps).first(where: { $0.downloadURL == url }) {
            sendToContainer(package)
        } else {
            statusTitle = "Send to Container"
            statusMessage = "Choose a catalog listing before sending its app archive to a Container."
        }
    }
}
