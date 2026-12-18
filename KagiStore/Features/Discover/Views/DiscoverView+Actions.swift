// Copyright (c) KagiStore. All rights reserved.
// Related modal and download workflows remain together in this extension.
// swiftlint:disable file_length

import Foundation
import KagiStoreMachO
import KagiStoreNetwork
import Signing
import Storage
import SwiftData
import SwiftUI
import UIKit

extension DiscoverView {
    @ViewBuilder
    func modalContent(for modal: DiscoverModal) -> some View {
        switch modal {
        case .sources:
            NavigationStack {
                SourcesRootView(container: container)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Done") { activeModal = nil }
                        }
                    }
            }
        case .addSource:
            QuickAddSourceSheet(
                existingURLs: Set(sources.map { $0.url.absoluteString }),
                onAdd: addSources
            )
        case .sourceTransfer:
            SourceTransferSheet(onImport: addSources)
        case .scanner:
            SourceQRScannerSheet(onScan: addScannedSource)
        case .resolveLink:
            DiscoverLinkResolverSheet(onResolve: resolveLink)
        case .watchlist:
            savedAppsSheet(title: "Watchlist", listings: watchlistListings, remove: removeFromWatchlist)
        case .updateAlerts:
            savedAppsSheet(title: "Update Alerts", listings: updateAlertListings, remove: removeUpdateAlert)
        }
    }

    @MainActor
    func seedCuratedSourcesIfNeeded() {
        guard sources.isEmpty,
              let catalogURL = Bundle.main.url(forResource: "CuratedRepos", withExtension: "json"),
              let data = try? Data(contentsOf: catalogURL),
              let catalog = try? JSONDecoder().decode(CuratedRepositoryCatalog.self, from: data) else {
            return
        }
        for entry in catalog.repos where entry.pinned && entry.verifiedOfficial == true {
            guard let url = try? SourceFeedParser().normalizeSourceURL(entry.url) else { continue }
            modelContext.insert(StoredRepoSource(
                name: entry.name,
                url: url,
                isFavorite: entry.pinned,
                isVerifiedOfficial: entry.verifiedOfficial == true
            ))
        }
    }

    func openIdentitySettings() {
        if container.tabs.visibleTabs.contains(.certificates) {
            container.tabs.select(.certificates)
        } else {
            container.tabs.settingsPresented = true
        }
    }

    @MainActor
    func refreshSourcesIfDue() async {
        guard !sources.isEmpty,
              cellularMonitor.hasResolvedPath,
              cellularMonitor.isConnected else { return }
        let now = Date.now.timeIntervalSince1970
        let latestSuccessfulRefresh = sources.map { $0.lastRefreshedAt.timeIntervalSince1970 }.max() ?? 0
        guard now - max(lastBackgroundSyncAt, latestSuccessfulRefresh) >= 60 else { return }
        await refreshSources()
    }

    @MainActor
    func refreshSources(only requestedSources: [StoredRepoSource]? = nil) async {
        let sourcesToRefresh = requestedSources ?? sources
        let pendingSources = sourcesToRefresh.filter { !refreshingSourceIDs.contains($0.id) }
        guard !pendingSources.isEmpty else { return }
        guard !isRefreshing else {
            for source in pendingSources { pendingSourceRefreshes[source.id] = source }
            return
        }
        isRefreshing = true
        refreshingSourceIDs = Set(pendingSources.map(\.id))
        defer {
            isRefreshing = false
            refreshingSourceIDs.removeAll()
            let queuedSources = Array(pendingSourceRefreshes.values)
            pendingSourceRefreshes.removeAll()
            if !queuedSources.isEmpty {
                Task { @MainActor in await refreshSources(only: queuedSources) }
            }
        }
        await container.logger.record(.sourceRefreshStarted)
        let existingBundleIDs = Set(cachedApps.map { $0.bundleIdentifier.lowercased() })
        let githubTokens = await SourceGitHubTokenResolver.tokens(
            sources: sourcesToRefresh,
            installedApps: libraryApps,
            vault: container.vault
        )
        let outcome = await SourceRefreshCoordinator().refresh(
            sources: sourcesToRefresh,
            cachedApps: cachedApps,
            cachedNews: cachedNews,
            context: modelContext,
            feedKeys: await savedFeedKeys(for: sourcesToRefresh),
            githubTokens: githubTokens
        )
        container.refreshCertificateHealthWidget()
        refreshMessage = outcome.message
        await container.logger.record(outcome.failures.isEmpty ? .sourceRefreshCompleted : .sourceRefreshFailed)
        if outcome.refreshed > 0 {
            lastBackgroundSyncAt = Date.now.timeIntervalSince1970
            let refreshedApps = (try? modelContext.fetch(FetchDescriptor<StoredDiscoverApp>())) ?? []
            let newlyDiscovered = refreshedApps.filter {
                !existingBundleIDs.contains($0.bundleIdentifier.lowercased())
            }
            await SearchKeywordAlertNotifier.notifyForNewApps(newlyDiscovered)
            await queueAutomaticAppUpdates(from: refreshedApps)
            await scheduleUpdateNotifications()
        }
    }

    @MainActor
    private func queueAutomaticAppUpdates(from catalog: [StoredDiscoverApp]) async {
        guard UserDefaults.standard.bool(forKey: "automaticAppUpdatesEnabled") else { return }
        let installed = (try? modelContext.fetch(FetchDescriptor<StoredLibraryApp>())) ?? []
        let tracker = AppUpdateTracker()
        let summary = tracker.summary(installed: installed, catalog: catalog, sources: sources)
        let enabledSourceIDs = Set(sources.filter { $0.autoUpdateEnabled != false }.map(\.id))
        let packages = tracker.updatesToEnqueue(from: summary).filter { package in
            guard let sourceID = package.sourceID else { return false }
            return enabledSourceIDs.contains(sourceID)
        }
        guard !packages.isEmpty else { return }

        if UserDefaults.standard.bool(forKey: "wifiOnlyDownloads"), !cellularMonitor.isUsingWiFi {
            var queuedIDs = Set(wifiDeferredPackages.map { $0.bundleIdentifier.lowercased() })
            wifiDeferredPackages.append(contentsOf: packages.filter {
                queuedIDs.insert($0.bundleIdentifier.lowercased()).inserted
            })
            refreshMessage = "App updates were saved for the next Wi-Fi connection."
            return
        }
        requestDownloads(packages)
    }

    func addSources(_ entries: [SourceTransferEntry]) {
        let parser = SourceFeedParser()
        var seen = Set(sources.compactMap { try? parser.normalizeSourceURL($0.url).absoluteString })
        let additions = entries.compactMap { entry -> SourceTransferEntry? in
            guard let url = try? parser.normalizeSourceURL(entry.url),
                  url.scheme?.lowercased() == "https",
                  let host = url.host, !host.isEmpty,
                  seen.insert(url.absoluteString).inserted else { return nil }
            let mirror = entry.mirrorURL.flatMap { try? parser.normalizeSourceURL($0) }
                .flatMap { $0.scheme?.lowercased() == "https" && $0 != url ? $0 : nil }
            return SourceTransferEntry(name: entry.name, url: url, mirrorURL: mirror)
        }
        guard !additions.isEmpty else {
            activeModal = nil
            refreshMessage = "No new valid HTTPS sources were found."
            return
        }
        let addedSources = additions.map { entry in
            StoredRepoSource(name: entry.name, url: entry.url, mirrorURL: entry.mirrorURL)
        }
        for source in addedSources { modelContext.insert(source) }
        do {
            try modelContext.save()
            activeModal = nil
            Task { await refreshSources(only: addedSources) }
        } catch {
            refreshMessage = "The source list could not be saved: \(error.localizedDescription)"
        }
    }

    func pasteSourceLinks() {
        guard let text = UIPasteboard.general.string,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            refreshMessage = "The clipboard does not contain source links."
            return
        }
        do {
            let batch = try SourceListTransfer().parse(data: Data(text.utf8))
            guard !batch.entries.isEmpty else {
                refreshMessage = "No valid source links were found in the clipboard."
                return
            }
            addSources(batch.entries)
        } catch {
            refreshMessage = "The clipboard does not contain a supported source list."
        }
    }

    func addSource(name: String, url: URL) {
        addSources([SourceTransferEntry(name: name, url: url)])
    }

    func addScannedSource(_ value: String) {
        guard let url = try? SourceFeedParser().normalizeSourceURL(value) else {
            activeModal = nil
            refreshMessage = "The QR code does not contain a supported HTTP(S) source URL."
            return
        }
        let sourceName = url.host ?? "Repository"
        addSource(name: sourceName, url: url)
    }

    func resolveLink(_ value: String) {
        activeModal = nil
        let resolver = SearchIntentResolver()
        switch resolver.resolve(value) {
        case .package(let url, _):
            let name = url.deletingPathExtension().lastPathComponent
            let slug = name.replacingOccurrences(of: "[^A-Za-z0-9]+", with: ".", options: .regularExpression)
            let package = AppPackage(
                name: name.isEmpty ? "Direct package" : name,
                bundleIdentifier: "direct.\(url.host ?? "archive").\(slug.isEmpty ? "package" : slug)",
                version: "Direct link",
                downloadURL: url
            )
            requestDownloads([package])
        case .repositoryFeed(let url):
            addSource(name: url.host ?? "Repository", url: url)
        case .appStore(let url, let storeID, _):
            let match = allAppGroups.first { listing in
                listing.apps.contains { package in
                    if let storeID {
                        if package.appStoreID == storeID { return true }
                        if let metadataURL = package.appStoreURL,
                           resolver.appStoreID(in: metadataURL) == storeID { return true }
                    }
                    return package.appStoreURL.map {
                        resolver.canonicalAppStoreURL($0) == resolver.canonicalAppStoreURL(url)
                    } ?? false
                }
            }
            guard let match else {
                refreshMessage = "No configured source matches this App Store link. "
                    + "Refresh or add a source, then try again."
                return
            }
            showAppDetail(match)
        case .release(let owner, let repository):
            container.tabs.searchQuery = "\(owner)/\(repository)"
            container.tabs.select(.search)
        case .text:
            refreshMessage = "Enter a supported App Store, repository feed, or direct package link."
        }
    }

    func requestDownloads(_ packages: [AppPackage]) {
        requestDownloads(packages, followUpURL: nil)
    }

    @discardableResult
    func selectSourceIfNeeded(for package: AppPackage) -> Bool {
        let identifier = normalizedBundleIdentifier(package.bundleIdentifier)
        guard let listing = allAppGroups.first(where: {
            normalizedBundleIdentifier($0.bundleIdentifier) == identifier
        }), listing.requiresSourceSelection, selectedApp?.id != listing.id else {
            return false
        }
        showAppDetail(listing)
        return true
    }

    // Keep duplicate filtering and download-limit decisions in one coordinator method.
    // swiftlint:disable:next cyclomatic_complexity
    func requestDownloads(_ packages: [AppPackage], followUpURL: URL?) {
        for package in packages where selectSourceIfNeeded(for: package) {
            return
        }
        var uniquePackages: [AppPackage] = []
        var seenBundleIDs = Set<String>()
        for package in packages {
            if package.requiresPatreon == true {
                if let listing = allAppGroups.first(where: {
                    normalizedBundleIdentifier($0.bundleIdentifier)
                        == normalizedBundleIdentifier(package.bundleIdentifier)
                }) {
                    showAppDetail(listing)
                }
                refreshMessage = "This source marks \(package.name) as requiring creator support. Review its details and support link."
                continue
            }
            guard let url = package.downloadURL,
                  !url.isFileURL,
                  ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                  url.host != nil else {
                continue
            }
            let identifier = package.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if seenBundleIDs.insert(identifier).inserted { uniquePackages.append(package) }
        }
        guard !uniquePackages.isEmpty else { return }

        var packagesToEnqueue: [AppPackage] = []
        var hasRequestedExistingDownload = false
        for package in uniquePackages {
            guard let url = package.downloadURL else { continue }
            if let existing = container.downloads.downloads.first(where: {
                $0.remoteURL == url && $0.status != .failed
            }) {
                hasRequestedExistingDownload = true
                if existing.status == .paused { container.downloads.resume(existing.id) }
            } else {
                packagesToEnqueue.append(package)
            }
        }

        if packagesToEnqueue.isEmpty {
            if hasRequestedExistingDownload, followUpURL != nil { openLibraryForPendingWork() }
            return
        }
        if let followUpURL { pendingDownloadFollowUp = followUpURL }
        if UserDefaults.standard.bool(forKey: "wifiOnlyDownloads"), !cellularMonitor.isUsingWiFi {
            var knownIdentifiers = Set(wifiDeferredPackages.map { $0.bundleIdentifier.lowercased() })
            wifiDeferredPackages.append(contentsOf: packagesToEnqueue.filter {
                knownIdentifiers.insert($0.bundleIdentifier.lowercased()).inserted
            })
            refreshMessage = "Downloads were saved for the next Wi-Fi connection."
            pendingDownloadFollowUp = nil
            return
        }

        let hasLargePackage = packagesToEnqueue.contains { package in
            (package.fileSizeBytes ?? 0) > 200 * 1_024 * 1_024
        }
        if (cellularMonitor.isUsingCellular || !cellularMonitor.isConnected) && hasLargePackage {
            pendingLargePackages = packagesToEnqueue
            showingLargeDownloadConfirmation = true
        } else {
            enqueuePackages(packagesToEnqueue)
        }
    }

    private func fallbackURLs(for package: AppPackage) -> [URL] {
        let identifier = normalizedBundleIdentifier(package.bundleIdentifier)
        let alternatives = allAppGroups.first {
            normalizedBundleIdentifier($0.bundleIdentifier) == identifier
        }?.apps ?? []
        var seen = Set<URL>()
        if let primaryURL = package.downloadURL { seen.insert(primaryURL) }
        return rankedPackages(alternatives).compactMap { candidate in
            guard let url = candidate.downloadURL,
                  url.scheme?.lowercased() == "https",
                  url.host != nil,
                  seen.insert(url).inserted else { return nil }
            let hasSameVersion = !PreSignValidator.compareVersions(package.version, isLessThan: candidate.version)
                && !PreSignValidator.compareVersions(candidate.version, isLessThan: package.version)
            guard hasSameVersion else { return nil }
            if let expectedSHA256 = DownloadIntegrity.normalizedSHA256(package.sha256) {
                guard DownloadIntegrity.normalizedSHA256(candidate.sha256) == expectedSHA256 else { return nil }
            }
            return url
        }
    }

    func enqueuePackages(_ packages: [AppPackage]) {
        var enqueuedURLs = Set<URL>()
        for package in packages {
            guard let url = package.downloadURL, !url.isFileURL else { continue }
            let downloadID = container.downloads.enqueue(
                name: package.name,
                from: url,
                iconURL: package.iconURL,
                fallbackURLs: fallbackURLs(for: package),
                expectedBytes: package.fileSizeBytes,
                expectedSHA256: package.sha256
            )
            enqueuedURLs.insert(url)
            if url == pendingSandboxDownloadURL { pendingSandboxDownloadID = downloadID }
        }
        pendingLargePackages = []
        if let followUpURL = pendingDownloadFollowUp, enqueuedURLs.contains(followUpURL) {
            pendingDownloadFollowUp = nil
            openLibraryForPendingWork()
        }
    }

    func deferPendingPackagesForWiFi() {
        var knownIdentifiers = Set(wifiDeferredPackages.map { $0.bundleIdentifier.lowercased() })
        for package in pendingLargePackages
            where knownIdentifiers.insert(package.bundleIdentifier.lowercased()).inserted {
            wifiDeferredPackages.append(package)
        }
        pendingLargePackages = []
        enqueueWiFiDeferredPackages()
    }

    func enqueueWiFiDeferredPackages() {
        guard cellularMonitor.isUsingWiFi, !wifiDeferredPackages.isEmpty else { return }
        let packages = wifiDeferredPackages
        wifiDeferredPackages = []
        enqueuePackages(packages)
    }

    func presentQuickActions(for package: AppPackage) {
        let identifier = normalizedBundleIdentifier(package.bundleIdentifier)
        guard !selectSourceIfNeeded(for: package) else { return }
        let isUpdate = libraryApps.contains { app in
            normalizedBundleIdentifier(app.bundleIdentifier) == identifier
                && PreSignValidator.compareVersions(app.version, isLessThan: package.version)
        }
        activePresentation = .quickActions(package, isUpdate: isUpdate)
    }

    func requestInstall(_ package: AppPackage, mode: StoreInstallMode) {
        let identifier = normalizedBundleIdentifier(package.bundleIdentifier)
        guard !selectSourceIfNeeded(for: package) else { return }
        if mode == .customize {
            if let listing = allAppGroups.first(where: {
                normalizedBundleIdentifier($0.bundleIdentifier) == identifier
            }) {
                showAppDetail(listing)
            }
            return
        }
        if mode == .downloadOnly {
            requestDownloads([package])
            return
        }
        if let installed = libraryApps.first(where: {
            normalizedBundleIdentifier($0.bundleIdentifier) == identifier
        }) {
            activePresentation = .signing(
                installed,
                startsWithAppCloner: false,
                startsWithTweaks: false,
                startsWithInstall: mode == .downloadSignAndInstall
            )
            return
        }
        if mode == .downloadSignAndInstall {
            guard package.requiresPatreon != true,
                  let url = package.downloadURL,
                  !url.isFileURL,
                  ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                  url.host != nil else {
                refreshMessage = "A valid downloadable archive is not available for this app."
                return
            }
            container.tabs.markStoreInstall(for: package.bundleIdentifier)
        }
        requestDownloads([package], followUpURL: package.downloadURL)
        refreshMessage = mode == .downloadSignAndInstall
            ? "The archive will open in Library for signing and device installation."
            : "The archive will open in Library, where you can continue signing."
    }

    func signFromChart(_ listing: GroupedAppListing, withTweaks: Bool, clone: Bool = false) {
        let bundleIdentifier = storefrontBaseBundleIdentifier(listing.bundleIdentifier)
        if let app = libraryApps.first(where: {
            storefrontBaseBundleIdentifier($0.bundleIdentifier) == bundleIdentifier
        }) {
            activePresentation = .signing(
                app,
                startsWithAppCloner: clone,
                startsWithTweaks: withTweaks,
                startsWithInstall: false
            )
            return
        }
        if listing.requiresSourceSelection, selectedApp?.id != listing.id {
            showAppDetail(listing)
            return
        }
        guard let package = listing.apps.first, let url = package.downloadURL, !url.isFileURL else {
            refreshMessage = "Downloadable archive is not available for this listing."
            return
        }
        requestDownloads([package], followUpURL: url)
    }

    func installToSandbox(_ listing: GroupedAppListing) {
        if listing.requiresSourceSelection, selectedApp?.id != listing.id {
            showAppDetail(listing)
            return
        }
        guard let package = listing.apps.first, let url = package.downloadURL else {
            refreshMessage = "Downloadable archive is not available for this listing."
            return
        }
        if package.requiresPatreon == true {
            requestDownloads([package])
            return
        }
        if url.isFileURL {
            guard FileManager.default.fileExists(atPath: url.path) else {
                refreshMessage = "The local archive could not be found."
                return
            }
            openVirtualSandbox(with: url)
            return
        }
        if let existing = container.downloads.downloads.first(where: {
            $0.remoteURL == url && $0.status == .completed
        }) {
            guard let archiveURL = existing.localURL else {
                refreshMessage = "The completed transfer has no local archive path."
                return
            }
            openVirtualSandbox(with: archiveURL)
            return
        }
        pendingSandboxDownloadURL = url
        if let existing = container.downloads.downloads.first(where: {
            $0.remoteURL == url && $0.status != .failed
        }) {
            pendingSandboxDownloadID = existing.id
            if existing.status == .paused { container.downloads.resume(existing.id) }
            handlePendingSandboxDownload(container.downloads.downloads)
            return
        }
        requestDownloads([package])
    }

    func handlePendingSandboxDownload(_ downloads: [ManagedDownload]) {
        guard let url = pendingSandboxDownloadURL else { return }
        if let downloadID = pendingSandboxDownloadID,
           !downloads.contains(where: { $0.id == downloadID }) {
            pendingSandboxDownloadURL = nil
            pendingSandboxDownloadID = nil
            return
        }
        guard let download = downloads.first(where: { $0.remoteURL == url }) else { return }
        if download.status == .completed, let archiveURL = download.localURL {
            pendingSandboxDownloadURL = nil
            pendingSandboxDownloadID = nil
            openVirtualSandbox(with: archiveURL)
        } else if download.status == .failed {
            pendingSandboxDownloadURL = nil
            pendingSandboxDownloadID = nil
            refreshMessage = download.errorMessage ?? "The archive download failed."
        }
    }

    func openVirtualSandbox(with archiveURL: URL?) {
        activePresentation = .virtualSandbox(archiveURL)
    }

    func refreshSandboxedBundleIdentifiers() {
        guard let profiles = try? container.virtualContainerProfileStore.load() else {
            sandboxedBundleIdentifiers = []
            return
        }
        let identifiers = profiles.flatMap { profile in
            container.makeAppContainerRuntime(for: profile).guests().map {
                storefrontBaseBundleIdentifier($0.bundleIdentifier)
            }
        }
        sandboxedBundleIdentifiers = Set(identifiers)
    }

    private func openLibraryForPendingWork() {
        pendingDownloadFollowUp = nil
        if !container.tabs.visibleTabs.contains(.library) {
            container.tabs.setVisible(true, for: .library)
        }
        container.tabs.select(.library)
    }

    private func storefrontBaseBundleIdentifier(_ value: String) -> String {
        value.components(separatedBy: ".clone.").first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            ?? value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    func recordRecentlyViewed(_ listing: GroupedAppListing) {
        var identifiers = DiscoverPreferenceStore.identifiers(from: recentlyViewedStorage)
        let normalized = listing.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        identifiers.removeAll { $0 == normalized }
        identifiers.insert(normalized, at: 0)
        recentlyViewedStorage = DiscoverPreferenceStore.encodedIdentifiers(Array(identifiers.prefix(12)))
    }

    func removeFromWatchlist(_ identifier: String) {
        watchlistStorage = removing(identifier, from: watchlistStorage)
    }

    func removeUpdateAlert(_ identifier: String) {
        alertsStorage = removing(identifier, from: alertsStorage)
    }

    @MainActor
    private func scheduleUpdateNotifications() async {
        let freshApps = (try? modelContext.fetch(FetchDescriptor<StoredDiscoverApp>())) ?? cachedApps
        await DiscoverUpdateNotifications.checkForUpdates(
            libraryApps: libraryApps,
            cachedApps: freshApps,
            storedIdentifiers: alertsStorage
        )
    }

    @MainActor
    private func savedFeedKeys(for sourcesToRefresh: [StoredRepoSource]) async -> [UUID: Data] {
        var keys: [UUID: Data] = [:]
        for source in sourcesToRefresh {
            if let key = try? await container.vault.data(for: SourceFeedKeychainKey.key(for: source.id)) {
                keys[source.id] = key
            }
        }
        return keys
    }

    private func savedAppsSheet(
        title: String,
        listings: [GroupedAppListing],
        remove: @escaping (String) -> Void
    ) -> some View {
        DiscoverSavedAppsView(
            title: title,
            listings: listings,
            allListings: allAppGroups,
            container: container,
            manager: container.downloads,
            usesCellular: cellularMonitor.isUsingCellular,
            requestDownload: { package in requestDownloads([package]) },
            remove: remove
        )
    }

    private func removing(_ identifier: String, from storedValue: String) -> String {
        let normalized = identifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let retained = DiscoverPreferenceStore.identifiers(from: storedValue).filter { $0 != normalized }
        return DiscoverPreferenceStore.encodedIdentifiers(retained)
    }

}
