// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import Signing
import Storage
import SwiftUI

extension DiscoverView {
    @ToolbarContentBuilder
    var discoverToolbar: some ToolbarContent {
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
        ToolbarItemGroup(placement: .topBarLeading) {
            Button {
                Task { await refreshSources() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .rotationEffect(.degrees(isRefreshing ? 180 : 0))
                    .animation(reduceMotionEnabled ? nil : .easeInOut(duration: 0.3), value: isRefreshing)
            }
            .disabled(isRefreshing || sources.isEmpty)
            .accessibilityLabel(isRefreshing ? "Refreshing sources" : "Refresh sources")
            .accessibilityHint("Refreshes app listings and release information")
        }
        ToolbarItem(placement: .topBarTrailing) {
            ProfileAvatarButton {
                container.tabs.accountPresented = true
            }
            .accessibilityIdentifier("discover.profile")
        }
    }

    @ViewBuilder
    var appDetailDestination: some View {
        if let selectedApp {
            AppDetailView(
                listing: selectedApp,
                container: container,
                manager: container.downloads,
                relatedListings: allAppGroups,
                usesCellular: cellularMonitor.isUsingCellular,
                requestDownload: { requestDownloads([$0]) },
                requestInstall: { package, mode in requestInstall(package, mode: mode) }
            )
        }
    }

    var latestSuccessfulSourceSync: Date? {
        sources.map(\.lastRefreshedAt).filter { $0 != .distantPast }.max()
    }

    var shouldShowCachedStatus: Bool {
        (cellularMonitor.hasResolvedPath && !cellularMonitor.isConnected)
            || sources.contains(where: { $0.lastRefreshFailed == true })
    }

    var orderedShelves: [DiscoverShelfKind] {
        let hidden = DiscoverShelfKind.decodeHidden(hiddenShelvesStorage)
        return DiscoverShelfKind.decodeOrder(shelfOrderStorage).filter { !hidden.contains($0) }
    }

    @ViewBuilder
    func shelfContent(for shelf: DiscoverShelfKind) -> some View {
        switch shelf {
        case .pinnedSources:
            ForEach(favoriteSources) { source in
                DiscoverAppShelf(
                    title: source.name,
                    listings: allAppGroups.filter { $0.apps.contains(where: { $0.sourceID == source.id }) },
                    sources: sources,
                    manager: container.downloads,
                    onRequestDownload: { presentQuickActions(for: $0) },
                    onRequestInstall: requestInstall,
                    onSendToContainer: installToSandbox,
                    selection: selectedAppBinding
                )
            }
        case .recentlyAdded:
            DiscoverAppShelf(
                title: "Recently Added",
                listings: recentlyAddedListings,
                sources: sources,
                manager: container.downloads,
                onRequestDownload: { presentQuickActions(for: $0) },
                onRequestInstall: requestInstall,
                onSendToContainer: installToSandbox,
                selection: selectedAppBinding
            )
        case .recentlyViewed:
            if !recentlyViewedListings.isEmpty {
                DiscoverAppShelf(
                    title: "Recently Viewed",
                    listings: recentlyViewedListings,
                    sources: sources,
                    manager: container.downloads,
                    onRequestDownload: { presentQuickActions(for: $0) },
                    onRequestInstall: requestInstall,
                    onSendToContainer: installToSandbox,
                    selection: selectedAppBinding
                )
            }
        }
    }

    var favoriteSources: [StoredRepoSource] {
        discoverSources.filter(\.isFavorite).sorted {
            let left = $0.sortIndex ?? Int.max
            let right = $1.sortIndex ?? Int.max
            return left == right ? $0.name.localizedStandardCompare($1.name) == .orderedAscending : left < right
        }
    }

    var storefrontEmptyState: some View {
        VStack(alignment: .leading, spacing: 14) {
            ContentUnavailableView(
                searchQuery.isEmpty ? "Your next favorite app" : "No matching apps",
                systemImage: searchQuery.isEmpty ? "sparkles" : "magnifyingglass",
                description: Text(searchQuery.isEmpty
                    ? "Add a repository to fill your personalized storefront."
                    : "Try another name, category, or bundle identifier.")
            )
            if searchQuery.isEmpty {
                HStack(spacing: 12) {
                    ForEach(0..<3, id: \.self) { index in
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .fill(.quaternary)
                            .frame(height: 108)
                            .overlay {
                                VStack(alignment: .leading, spacing: 8) {
                                    SkeletonShimmerView(cornerRadius: 11)
                                        .frame(width: 44, height: 44)
                                    SkeletonShimmerView(cornerRadius: 4)
                                        .frame(width: 70, height: 8)
                                    SkeletonShimmerView(cornerRadius: 4)
                                        .frame(width: 44, height: 6)
                                }
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                                .padding(12)
                            }
                            .opacity(1 - Double(index) * 0.13)
                            .offset(y: index == 1 ? 8 : 0)
                    }
                }
                .accessibilityHidden(true)
                Button("Add a repository", systemImage: "plus") { activeModal = .addSource }
                    .buttonStyle(.borderedProminent)
                    .frame(maxWidth: .infinity)
            } else {
                Button("Clear Search", systemImage: "xmark.circle") {
                    searchQuery = ""
                }
                .buttonStyle(.bordered)
                .frame(maxWidth: .infinity)
            }
        }
        .padding(.horizontal)
        .transition(.opacity.combined(with: .move(edge: .bottom)))
    }

    var activeQueuePill: some View {
        Group {
            if container.activeWorkCount > 0 {
                Button {
                    container.tabs.downloadsPresented = true
                } label: {
                    HStack(spacing: 8) {
                        ZStack {
                            Circle()
                                .stroke(Color.accentColor.opacity(0.2), lineWidth: 2)
                            if container.downloads.activeCount > 0 {
                                Circle()
                                    .trim(from: 0, to: min(1, max(0.04, container.downloads.aggregateProgress)))
                                    .stroke(
                                        Color.accentColor,
                                        style: StrokeStyle(lineWidth: 2, lineCap: .round)
                                    )
                                    .rotationEffect(.degrees(-90))
                                    .animation(
                                        reduceMotionEnabled ? nil : .smooth(duration: 0.35),
                                        value: container.downloads.aggregateProgress
                                    )
                            } else {
                                Circle()
                                    .trim(from: 0, to: 0.78)
                                    .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                                    .rotationEffect(.degrees(-90))
                                    .modifier(QueueRingMotion())
                            }
                            let isSigningOnly = container.activeSigningOperations > 0
                                && container.downloads.activeCount == 0
                            Image(systemName: isSigningOnly ? "signature" : "arrow.down")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.tint)
                        }
                        .frame(width: 22, height: 22)
                        Text("\(container.activeWorkCount)")
                            .font(.caption.weight(.bold).monospacedDigit())
                    }
                    .padding(.horizontal, 10)
                    .frame(minHeight: 36)
                    .background(.thinMaterial, in: Capsule())
                    .overlay { Capsule().strokeBorder(Color.accentColor.opacity(0.16)) }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(
                    "Active queue, \(container.activeWorkCount) task\(container.activeWorkCount == 1 ? "" : "s")"
                )
                .accessibilityHint("Opens downloads and signing activity")
                .transition(
                    reduceMotionEnabled ? .opacity : .move(edge: .top).combined(with: .opacity)
                )
            }
        }
        .animation(
            reduceMotionEnabled ? nil : .snappy(duration: 0.25),
            value: container.activeWorkCount > 0
        )
    }

    var addMenu: some View {
        Menu {
            Button("Add Repository URL", systemImage: "link") { activeModal = .addSource }
            Button("Scan QR Source", systemImage: "qrcode.viewfinder") { activeModal = .scanner }
            Button("Paste App Store / IPA Link", systemImage: "doc.on.clipboard") { activeModal = .resolveLink }
            Divider()
            Button("Watchlist", systemImage: "bookmark") { activeModal = .watchlist }
            Button("Update Alerts", systemImage: "bell") { activeModal = .updateAlerts }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 16, weight: .semibold))
                .frame(width: 36, height: 36)
                .background(.thinMaterial, in: Circle())
        }
        .accessibilityLabel("Add repository or open saved lists")
    }

    var discoverSources: [StoredRepoSource] {
        sources.filter { $0.isHiddenFromDiscover != true }
    }

    var allAppGroups: [GroupedAppListing] {
        cachedAllAppGroups
    }

    var discoverCatalogInputSignature: Int {
        var hasher = Hasher()
        for app in cachedApps {
            hasher.combine(app.id)
            hasher.combine(app.sourceID)
            hasher.combine(app.updatedAt)
            hasher.combine(app.name)
            hasher.combine(app.bundleIdentifier)
            hasher.combine(app.version)
            hasher.combine(app.category)
            hasher.combine(app.developerName)
            hasher.combine(app.releaseDate)
        }
        for source in sources {
            hasher.combine(source.id)
            hasher.combine(source.isHiddenFromDiscover == true)
        }
        return hasher.finalize()
    }

    var discoverListingFilterInputSignature: Int {
        var hasher = Hasher()
        for listing in cachedAllAppGroups {
            hasher.combine(listing.bundleIdentifier)
            for app in listing.apps {
                hasher.combine(app.id)
                hasher.combine(app.version)
                hasher.combine(app.name)
                hasher.combine(app.category)
                hasher.combine(app.developerName)
                hasher.combine(app.iconURL)
                hasher.combine(app.releaseDate)
            }
        }
        for entry in cachedAppUpdatedDateEntries {
            hasher.combine(entry.bundleIdentifier)
            hasher.combine(entry.updatedAt)
        }
        for app in libraryApps {
            hasher.combine(app.bundleIdentifier)
            hasher.combine(app.version)
        }
        hasher.combine(selectedCategory.rawValue)
        hasher.combine(selectedSourceID)
        hasher.combine(searchQuery)
        return hasher.finalize()
    }

    @MainActor
    func rebuildDiscoverGroups() async {
        let hiddenSourceIDs = Set(sources.filter { $0.isHiddenFromDiscover == true }.map(\.id))
        let packages = cachedApps.filter { !hiddenSourceIDs.contains($0.sourceID) }.map(\.storefrontPackage)
        let updatedDates = cachedApps.map {
            DiscoverPackageDateSnapshot(bundleIdentifier: $0.bundleIdentifier, updatedAt: $0.updatedAt)
        }
        let groupingTask = Task.detached(priority: .utility) {
            DiscoverListingDeduplicator.grouped(packages)
        }
        let groups = await withTaskCancellationHandler {
            await groupingTask.value
        } onCancel: {
            groupingTask.cancel()
        }
        guard !Task.isCancelled else { return }
        cachedAllAppGroups = groups
        cachedAppUpdatedDateEntries = updatedDates
    }

    @MainActor
    func rebuildDiscoverListings() async {
        let groups = cachedAllAppGroups
        let updatedDates = cachedAppUpdatedDateEntries
        let libraryVersions = libraryApps.map {
            DiscoverLibraryVersionSnapshot(bundleIdentifier: $0.bundleIdentifier, version: $0.version)
        }
        let requestedSourceID = selectedSourceID.flatMap { id in
            discoverSources.contains(where: { $0.id == id }) ? id : nil
        }
        let category = selectedCategory
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let filteringTask = Task.detached(priority: .utility) {
            DiscoverListingFilter.compute(
                groups: groups,
                updatedDates: updatedDates,
                libraryVersions: libraryVersions,
                category: category,
                query: query,
                sourceID: requestedSourceID
            )
        }
        let result = await withTaskCancellationHandler {
            await filteringTask.value
        } onCancel: {
            filteringTask.cancel()
        }
        guard !Task.isCancelled else { return }
        cachedFilteredAppGroups = result.filteredGroups
        cachedUpdateBundleIdentifiers = result.updateBundleIdentifiers
    }

    func rankedPackages(_ packages: [AppPackage]) -> [AppPackage] {
        packages.sorted { lhs, rhs in
            if PreSignValidator.compareVersions(lhs.version, isLessThan: rhs.version) { return false }
            if PreSignValidator.compareVersions(rhs.version, isLessThan: lhs.version) { return true }
            let leftDate = lhs.releaseDate ?? .distantPast
            let rightDate = rhs.releaseDate ?? .distantPast
            if leftDate != rightDate { return leftDate > rightDate }
            let leftFavorite = sources.first(where: { $0.id == lhs.sourceID })?.isFavorite == true
            let rightFavorite = sources.first(where: { $0.id == rhs.sourceID })?.isFavorite == true
            if leftFavorite != rightFavorite { return leftFavorite }
            let leftSecure = isValidHTTPS(lhs.downloadURL)
            let rightSecure = isValidHTTPS(rhs.downloadURL)
            if leftSecure != rightSecure { return leftSecure }
            return lhs.bundleIdentifier.localizedStandardCompare(rhs.bundleIdentifier) == .orderedAscending
        }
    }

    private func isValidHTTPS(_ url: URL?) -> Bool {
        url?.scheme?.lowercased() == "https" && url?.host != nil
    }

    var appGroups: [GroupedAppListing] {
        cachedFilteredAppGroups
    }

    var updateBundleIdentifiers: Set<String> { cachedUpdateBundleIdentifiers }

    var uniqueNews: [StoredRepoNews] {
        let hiddenSourceIDs = Set(sources.filter { $0.isHiddenFromDiscover == true }.map(\.id))
        return RepoNewsDeduplicator.unique(cachedNews.filter { !hiddenSourceIDs.contains($0.sourceID) })
    }

    var watchlistListings: [GroupedAppListing] {
        listings(with: DiscoverPreferenceStore.identifiers(from: watchlistStorage))
    }

    var updateAlertListings: [GroupedAppListing] {
        listings(with: DiscoverPreferenceStore.identifiers(from: alertsStorage))
    }

    var recentlyViewedListings: [GroupedAppListing] {
        listings(with: DiscoverPreferenceStore.identifiers(from: recentlyViewedStorage))
    }

    var recentlyAddedListings: [GroupedAppListing] {
        Array(allAppGroups.prefix(8))
    }

    func isWatchlisted(_ identifier: String) -> Bool {
        DiscoverPreferenceStore.identifiers(from: watchlistStorage).contains(normalizedBundleIdentifier(identifier))
    }

    func hasUpdateAlert(_ identifier: String) -> Bool {
        DiscoverPreferenceStore.identifiers(from: alertsStorage).contains(normalizedBundleIdentifier(identifier))
    }

    func toggleWatchlist(_ identifier: String) {
        watchlistStorage = toggled(identifier, in: watchlistStorage)
    }

    func toggleUpdateAlert(_ identifier: String) {
        if hasUpdateAlert(identifier) {
            alertsStorage = toggled(identifier, in: alertsStorage)
            return
        }
        Task { @MainActor in
            await DiscoverUpdateNotifications.requestAuthorization()
            alertsStorage = toggled(identifier, in: alertsStorage)
            await DiscoverUpdateNotifications.checkForUpdates(
                libraryApps: libraryApps,
                cachedApps: cachedApps,
                storedIdentifiers: alertsStorage
            )
        }
    }

    private func listings(with identifiers: [String]) -> [GroupedAppListing] {
        let index = Dictionary(uniqueKeysWithValues: allAppGroups.map { ($0.bundleIdentifier, $0) })
        return identifiers.compactMap { index[normalizedBundleIdentifier($0)] }
    }

    func normalizedBundleIdentifier(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private func toggled(_ identifier: String, in storedValue: String) -> String {
        var identifiers = DiscoverPreferenceStore.identifiers(from: storedValue)
        let normalized = normalizedBundleIdentifier(identifier)
        if identifiers.contains(normalized) {
            identifiers.removeAll { $0 == normalized }
        } else {
            identifiers.insert(normalized, at: 0)
        }
        return DiscoverPreferenceStore.encodedIdentifiers(identifiers)
    }
}

private struct QueueRingMotion: ViewModifier {
    @Environment(\.appReduceMotionEnabled) private var reduceMotion

    func body(content: Content) -> some View {
        if reduceMotion {
            content
        } else {
            content.phaseAnimator([0.0, 1.0]) { ring, phase in
                ring.rotationEffect(.degrees(phase * 360))
            } animation: { _ in
                .linear(duration: 1.15)
            }
        }
    }
}
