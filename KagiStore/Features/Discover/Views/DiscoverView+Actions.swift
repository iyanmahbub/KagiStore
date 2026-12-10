// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreMachO
import KagiStoreNetwork
import Storage
import SwiftData
import SwiftUI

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
            AddSourceSheet(onAdd: addSource)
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
        for entry in catalog.repos {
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

    func refreshSources() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        await container.logger.record(.sourceRefreshStarted)
        let outcome = await SourceRefreshCoordinator().refresh(
            sources: sources,
            cachedApps: cachedApps,
            cachedNews: cachedNews,
            context: modelContext,
            feedKeys: await savedFeedKeys()
        )
        refreshMessage = outcome.message
        await container.logger.record(outcome.failures.isEmpty ? .sourceRefreshCompleted : .sourceRefreshFailed)
        if outcome.refreshed > 0 { await scheduleUpdateNotifications() }
    }

    func addSource(name: String, url: URL) {
        guard !sources.contains(where: { $0.url == url }) else {
            activeModal = nil
            refreshMessage = "That source is already configured."
            return
        }
        modelContext.insert(StoredRepoSource(name: name, url: url))
        try? modelContext.save()
        activeModal = nil
        Task { await refreshSources() }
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
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              url.host != nil else {
            refreshMessage = "Enter a valid HTTP(S) App Store or IPA link."
            return
        }
        if url.pathExtension.lowercased() == "ipa" {
            let name = url.deletingPathExtension().lastPathComponent
            let slug = name.replacingOccurrences(of: "[^A-Za-z0-9]+", with: ".", options: .regularExpression)
            let package = AppPackage(
                name: name.isEmpty ? "IPA download" : name,
                bundleIdentifier: "direct.\(url.host ?? "archive").\(slug.isEmpty ? "package" : slug)",
                version: "Direct link",
                downloadURL: url
            )
            requestDownloads([package])
            return
        }
        guard isSupportedAppStoreHost(url.host) else {
            refreshMessage = "Use an apps.apple.com App Store link or a direct .ipa URL."
            return
        }
        let storeID = appStoreIdentifier(in: url)
        let match = allAppGroups.first { listing in
            listing.apps.contains { package in
                if let storeID {
                    let metadataID = package.appStoreID?.trimmingCharacters(in: .whitespacesAndNewlines)
                    let urlID = package.appStoreURL.flatMap { appStoreIdentifier(in: $0) }
                    if metadataID == storeID || urlID == storeID { return true }
                }
                return package.appStoreURL.map { canonicalLink($0) == canonicalLink(url) } ?? false
            }
        }
        guard let match else {
            refreshMessage = "No configured source matches this App Store link. "
                + "Refresh or add a source, then try again."
            return
        }
        selectedApp = match
    }

    func requestDownloads(_ packages: [AppPackage]) {
        requestDownloads(packages, followUpURL: nil)
    }

    func requestDownloads(_ packages: [AppPackage], followUpURL: URL?) {
        var uniquePackages: [AppPackage] = []
        var seenBundleIDs = Set<String>()
        for package in packages {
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

    func enqueuePackages(_ packages: [AppPackage]) {
        var enqueuedURLs = Set<URL>()
        for package in packages {
            guard let url = package.downloadURL, !url.isFileURL else { continue }
            let downloadID = container.downloads.enqueue(name: package.name, from: url)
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
        for package in pendingLargePackages {
            if knownIdentifiers.insert(package.bundleIdentifier.lowercased()).inserted {
                wifiDeferredPackages.append(package)
            }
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

    func signFromChart(_ listing: GroupedAppListing, withTweaks: Bool, clone: Bool = false) {
        let bundleIdentifier = storefrontBaseBundleIdentifier(listing.bundleIdentifier)
        if let app = libraryApps.first(where: {
            storefrontBaseBundleIdentifier($0.bundleIdentifier) == bundleIdentifier
        }) {
            activePresentation = .signing(
                app,
                startsWithAppCloner: clone,
                startsWithTweaks: withTweaks
            )
            return
        }
        guard let package = listing.apps.first, let url = package.downloadURL, !url.isFileURL else {
            refreshMessage = "Downloadable archive is not available for this listing."
            return
        }
        requestDownloads([package], followUpURL: url)
    }

    func installToSandbox(_ listing: GroupedAppListing) {
        guard let package = listing.apps.first, let url = package.downloadURL else {
            refreshMessage = "Downloadable archive is not available for this listing."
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
    private func savedFeedKeys() async -> [UUID: Data] {
        var keys: [UUID: Data] = [:]
        for source in sources {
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

    private func isSupportedAppStoreHost(_ host: String?) -> Bool {
        guard let host = host?.lowercased() else { return false }
        return host == "apps.apple.com" || host == "itunes.apple.com"
    }

    private func appStoreIdentifier(in url: URL) -> String? {
        let pattern = #"(?:^|/)id([0-9]+)(?:/|$)"#
        let searchRange = NSRange(url.path.startIndex..<url.path.endIndex, in: url.path)
        guard let expression = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = expression.firstMatch(in: url.path, range: searchRange),
              let identifierRange = Range(match.range(at: 1), in: url.path) else {
            return nil
        }
        return String(url.path[identifierRange])
    }

    private func canonicalLink(_ url: URL) -> String {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url.absoluteString.lowercased()
        }
        components.scheme = components.scheme?.lowercased()
        components.host = components.host?.lowercased()
        components.fragment = nil
        let identifiers = components.queryItems?.filter { $0.name.lowercased() == "id" } ?? []
        components.queryItems = identifiers.isEmpty ? nil : identifiers
        while components.path.count > 1 && components.path.hasSuffix("/") {
            components.path.removeLast()
        }
        return components.url?.absoluteString ?? url.absoluteString.lowercased()
    }
}
