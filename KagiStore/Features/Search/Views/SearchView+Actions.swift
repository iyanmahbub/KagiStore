// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreNetwork
import Storage
import SwiftData
import SwiftUI
import UIKit

extension SearchView {
    func searchResult(from match: UniversalSearchResult) -> SearchFeature.Result {
        let item = match.representative
        let kind: SearchFeature.ResultKind = switch match.domain {
        case .catalog: .catalogApp
        case .library: .libraryApp
        case .tweak: .tweak
        case .news: .news
        }
        let sourceCount = Set(match.sources.compactMap(\.sourceID)).count
        var details = [item.subtitle, item.developerName]
        if match.domain == .catalog {
            details.append("\(sourceCount) source\(sourceCount == 1 ? "" : "s")")
            if match.isInLibrary { details.append("In Library") }
        } else if match.domain == .library {
            details.append("In Library")
        }
        return SearchFeature.Result(
            id: match.id,
            kind: kind,
            title: item.title,
            subtitle: details.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "),
            bundleIdentifier: item.bundleIdentifier,
            version: item.version,
            context: item.id,
            sourceCount: sourceCount,
            isInLibrary: match.isInLibrary,
            developerName: item.developerName,
            iconURL: item.iconURL,
            updatedAt: item.updatedAt,
            fileSizeBytes: item.fileSizeBytes,
            isFreeAccountCompatible: item.isFreeAccountCompatible,
            isTweaked: item.isTweaked,
            score: match.score
        )
    }

    @MainActor
    func refreshUniversalSearch() async {
        let inputSignature = searchDocumentsInputSignature
        if cachedDocumentSignature != inputSignature {
            let documentSnapshot = UniversalSearchIndexBuilder.snapshot(
                apps: cachedApps,
                library: libraryApps,
                tweaks: tweaks,
                news: cachedNews,
                sources: sources
            )
            let documentTask = Task.detached(priority: .utility) {
                UniversalSearchIndexBuilder.documents(from: documentSnapshot)
            }
            let documents = await withTaskCancellationHandler {
                await documentTask.value
            } onCancel: {
                documentTask.cancel()
            }
            guard !Task.isCancelled else { return }
            searchDocuments = documents
            cachedDocumentSignature = inputSignature
            let pinnedIDs = Set(sources.filter(\.isFavorite).map(\.id))
            await universalSearchEngine.replaceIndex(with: documents, pinnedSourceIDs: pinnedIDs)
        }

        let localSnapshot = makeLocalSearchSnapshot(query: normalizedQuery, scope: scope)
        let searchTask = Task.detached(priority: .utility) {
            SearchIndex(snapshot: localSnapshot).results.filter {
                [.repository, .certificate, .account, .setting].contains($0.kind)
            }
        }
        let localResults = await withTaskCancellationHandler {
            await searchTask.value
        } onCancel: {
            searchTask.cancel()
        }
        guard !Task.isCancelled else { return }
        localSearchResults = localResults
        guard !normalizedQuery.isEmpty else {
            universalMatches = []
            return
        }
        let matches = await universalSearchEngine.search(normalizedQuery, filters: activeFilters)
        guard !Task.isCancelled else { return }
        universalMatches = matches
    }

    @MainActor
    private func makeLocalSearchSnapshot(query: String, scope: SearchFeature.Scope) -> SearchIndexSnapshot {
        SearchIndexSnapshot(
            sources: localSourceSnapshots(),
            cachedApps: localCatalogSnapshots(),
            libraryApps: localLibrarySnapshots(),
            tweaks: localTweakSnapshots(),
            certificates: localCertificateSnapshots(),
            accounts: localAccountSnapshots(),
            query: query,
            scope: scope
        )
    }

    @MainActor
    private func localSourceSnapshots() -> [SearchSourceSnapshot] {
        sources.map { source in
            let health = SourceHealthState(source: source)
            return SearchSourceSnapshot(
                id: source.id,
                name: source.name,
                url: source.url,
                healthTitle: health.title,
                healthDetail: health.detail
            )
        }
    }

    @MainActor
    private func localCatalogSnapshots() -> [SearchCatalogSnapshot] {
        cachedApps.map {
            SearchCatalogSnapshot(
                name: $0.name,
                bundleIdentifier: $0.bundleIdentifier,
                version: $0.version,
                updatedAt: $0.updatedAt,
                sourceID: $0.sourceID
            )
        }
    }

    @MainActor
    private func localLibrarySnapshots() -> [SearchLibrarySnapshot] {
        libraryApps.map {
            SearchLibrarySnapshot(
                id: $0.id,
                name: $0.name,
                bundleIdentifier: $0.bundleIdentifier,
                version: $0.version,
                originKind: $0.originKind
            )
        }
    }

    @MainActor
    private func localTweakSnapshots() -> [SearchTweakSnapshot] {
        tweaks.map {
            SearchTweakSnapshot(
                id: $0.id,
                name: $0.name,
                kindRaw: $0.kindRaw,
                dependencies: $0.dependencies,
                architectures: $0.architectures
            )
        }
    }

    @MainActor
    private func localCertificateSnapshots() -> [SearchCertificateSnapshot] {
        certificates.map {
            SearchCertificateSnapshot(
                id: $0.id,
                name: $0.name,
                teamName: $0.teamName,
                teamIdentifier: $0.teamIdentifier,
                serialNumberHex: $0.serialNumberHex,
                ocspStatusRaw: $0.ocspStatusRaw,
                entitlementKeys: $0.entitlementKeys,
                expirationDate: $0.expirationDate
            )
        }
    }

    @MainActor
    private func localAccountSnapshots() -> [SearchAccountSnapshot] {
        accounts.map {
            SearchAccountSnapshot(
                id: $0.id,
                appleIDEmail: $0.appleIDEmail,
                teamName: $0.teamName,
                teamIdentifier: $0.teamIdentifier,
                maxWeeklyAppIDs: $0.maxWeeklyAppIDs,
                registeredAppIDCount: $0.registeredAppIDCount
            )
        }
    }

    func appStoreListing(for url: URL, appID: String?) -> GroupedAppListing? {
        let canonical = intentResolver.canonicalAppStoreURL(url)
        let groups = SourceFeedParser().groupAppsByBundleID(cachedApps.map(\.storefrontPackage))
        return groups.first { listing in
            listing.apps.contains { package in
                if let appID, package.appStoreID == appID { return true }
                if let appURL = package.appStoreURL {
                    if let appID, intentResolver.appStoreID(in: appURL) == appID { return true }
                    return intentResolver.canonicalAppStoreURL(appURL) == canonical
                }
                return false
            }
        }
    }

    @MainActor
    func resolveLatestRelease(owner: String, repository: String) async {
        guard !isResolvingRelease else { return }
        isResolvingRelease = true
        intentError = nil
        defer { isResolvingRelease = false }
        do {
            releaseLookup = try await releaseResolver.latestRelease(owner: owner, repository: repository)
        } catch {
            intentError = error.localizedDescription
        }
    }

    @MainActor
    func addRepository(_ url: URL) {
        guard let normalized = try? SourceFeedParser().normalizeSourceURL(url) else {
            intentError = "This URL is not a supported repository feed."
            return
        }
        guard !sources.contains(where: { $0.url == normalized }) else {
            intentError = "This repository is already configured."
            return
        }
        let source = StoredRepoSource(name: normalized.host ?? "Repository", url: normalized)
        modelContext.insert(source)
        do {
            try modelContext.save()
            container.tabs.select(.discover)
            Task { @MainActor in
                let key = try? await container.vault.data(for: SourceFeedKeychainKey.key(for: source.id))
                let keys = key.map { [source.id: $0] } ?? [:]
                let githubTokens = await SourceGitHubTokenResolver.tokens(
                    sources: [source],
                    installedApps: libraryApps,
                    vault: container.vault
                )
                _ = await SourceRefreshCoordinator().refresh(
                    sources: [source],
                    cachedApps: [],
                    cachedNews: [],
                    context: modelContext,
                    feedKeys: keys,
                    githubTokens: githubTokens
                )
                container.refreshCertificateHealthWidget()
            }
        } catch {
            modelContext.delete(source)
            intentError = error.localizedDescription
        }
    }

    @MainActor
    func enqueueDirectPackage(_ url: URL, fileExtension: String) {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil else {
            intentError = "Only HTTP(S) package links can be queued."
            return
        }
        if UserDefaults.standard.bool(forKey: "wifiOnlyDownloads"), !connectivity.isUsingWiFi {
            let name = url.deletingPathExtension().lastPathComponent
            let safeName = name.replacingOccurrences(of: ".", with: "-")
            pendingPackage = AppPackage(
                name: name.isEmpty ? "Direct package" : name,
                bundleIdentifier: "direct.\(url.host ?? "download").\(safeName.isEmpty ? fileExtension : safeName)",
                version: "Direct link",
                downloadURL: url
            )
            deferPackageUntilWiFi()
            return
        }
        _ = container.downloads.enqueue(
            name: url.deletingPathExtension().lastPathComponent,
            from: url,
            fileName: url.lastPathComponent.isEmpty ? "download.\(fileExtension)" : url.lastPathComponent
        )
    }

    @MainActor
    func queuePackage(for result: SearchFeature.Result) {
        guard let package = catalogListing(for: result.bundleIdentifier ?? "")?.apps.first else { return }
        guard package.requiresPatreon != true else {
            intentError = "This source marks the archive as requiring creator support. Open its details to review the support link."
            return
        }
        guard let url = package.downloadURL,
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              url.host != nil else { return }
        if result.isInLibrary {
            openLibrary(for: result)
            return
        }
        if UserDefaults.standard.bool(forKey: "wifiOnlyDownloads"), !connectivity.isUsingWiFi {
            pendingPackage = package
            deferPackageUntilWiFi()
            return
        }
        if connectivity.isUsingCellular || !connectivity.isConnected,
           (package.fileSizeBytes ?? 0) > 200 * 1_024 * 1_024 {
            pendingPackage = package
            showingCellularConfirmation = true
            return
        }
        _ = container.downloads.enqueue(
            name: package.name,
            from: url,
            expectedBytes: package.fileSizeBytes,
            expectedSHA256: package.sha256
        )
    }

    func installStage(for result: SearchFeature.Result) -> OneViewInstallButton.Stage {
        if result.isInLibrary { return .completed }
        guard let package = catalogListing(for: result.bundleIdentifier ?? "")?.apps.first,
              let url = package.downloadURL else {
            return .unavailable("No downloadable package is available from this source.")
        }
        if package.requiresPatreon == true {
            return .unavailable("This source requires creator support before the archive can be downloaded.")
        }
        return OneViewInstallButton.Stage(
            download: container.downloads.downloads.first(where: { $0.remoteURL == url })
        )
    }

    func cancelPackage(for result: SearchFeature.Result) {
        guard let url = catalogListing(for: result.bundleIdentifier ?? "")?.apps.first?.downloadURL,
              let download = container.downloads.downloads.first(where: { $0.remoteURL == url }) else { return }
        container.downloads.cancel(download.id)
    }

    func openLibrary(for result: SearchFeature.Result) {
        container.tabs.select(.library)
    }

    @MainActor
    func confirmPackageDownload() {
        guard let package = pendingPackage,
              package.requiresPatreon != true,
              let url = package.downloadURL else { return }
        _ = container.downloads.enqueue(
            name: package.name,
            from: url,
            expectedBytes: package.fileSizeBytes,
            expectedSHA256: package.sha256
        )
        pendingPackage = nil
    }

    func deferPackageUntilWiFi() {
        guard let package = pendingPackage else { return }
        var queued = decodedWiFiDeferredPackages
        if !queued.contains(where: {
            $0.bundleIdentifier.caseInsensitiveCompare(package.bundleIdentifier) == .orderedSame
        }) {
            queued.append(package)
            wifiDeferredStorage = (try? JSONEncoder().encode(queued))?.base64EncodedString() ?? ""
        }
        pendingPackage = nil
        enqueueWiFiDeferredPackage()
    }

    func enqueueWiFiDeferredPackage() {
        guard connectivity.isUsingWiFi else { return }
        let packages = decodedWiFiDeferredPackages
        guard !packages.isEmpty else { return }
        wifiDeferredStorage = ""
        for package in packages {
            guard package.requiresPatreon != true,
                  let url = package.downloadURL else { continue }
            _ = container.downloads.enqueue(
                name: package.name,
                from: url,
                expectedBytes: package.fileSizeBytes,
                expectedSHA256: package.sha256
            )
        }
    }

    private var decodedWiFiDeferredPackages: [AppPackage] {
        guard let data = Data(base64Encoded: wifiDeferredStorage),
              let packages = try? JSONDecoder().decode([AppPackage].self, from: data) else { return [] }
        return packages
    }

    func libraryApp(for bundleIdentifier: String) -> StoredLibraryApp? {
        libraryApps.first {
            $0.bundleIdentifier.caseInsensitiveCompare(bundleIdentifier) == .orderedSame
        }
    }

    func openSigning(_ app: StoredLibraryApp, withTweaks: Bool, asClone: Bool) {
        signingWithTweaks = withTweaks
        signingAsClone = asClone
        appToSign = app
    }

    func requestSandboxInstall(for app: StoredLibraryApp) {
        guard let archiveURL = app.resolvedOriginalArchiveURL ?? app.resolvedArchiveURL else { return }
        container.tabs.requestSandboxImport(archiveURL)
        container.tabs.select(.discover)
    }

    func toggleUpdateAlert(_ bundleIdentifier: String) {
        let values = DiscoverPreferenceStore.identifiers(from: updateAlertsStorage)
        let normalized = bundleIdentifier.lowercased()
        let updated = values.contains(normalized)
            ? values.filter { $0 != normalized }
            : values + [normalized]
        updateAlertsStorage = DiscoverPreferenceStore.encodedIdentifiers(updated)
    }

    func saveKeywordAlert(_ value: String) {
        let term = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return }
        let alerts = keywordAlerts.filter { $0.localizedCaseInsensitiveCompare(term) != .orderedSame }
        keywordAlertsStorage = ([term] + alerts).prefix(12).joined(separator: "\n")
    }

    func removeKeywordAlert(_ value: String) {
        keywordAlertsStorage = keywordAlerts.filter {
            $0.localizedCaseInsensitiveCompare(value) != .orderedSame
        }.joined(separator: "\n")
    }

    @ViewBuilder
    func resultActions(for result: SearchFeature.Result) -> some View {
        switch result.kind {
        case .catalogApp:
            catalogResultActions(for: result)
        case .libraryApp:
            libraryResultActions(for: result)
        case .tweak:
            Button("Open Studio", systemImage: "slider.horizontal.3") {
                container.tabs.studioPresented = true
            }
        case .repository:
            Button("Open Discover", systemImage: "safari") { container.tabs.select(.discover) }
        case .news:
            if let story = cachedNews.first(where: { "news-\($0.id)" == result.id }) {
                ShareLink(item: [story.title, story.detail].compactMap { $0 }.joined(separator: "\n\n")) {
                    Label("Share Release", systemImage: "square.and.arrow.up")
                }
            }
        case .certificate, .account:
            Button("Open Certificates", systemImage: "checkmark.seal") {
                container.tabs.select(.certificates)
            }
        case .setting:
            Button("Open Settings", systemImage: "gearshape") { container.tabs.settingsPresented = true }
        }
    }

    @ViewBuilder
    private func catalogResultActions(for result: SearchFeature.Result) -> some View {
        let listing = result.bundleIdentifier.flatMap { catalogListing(for: $0) }
        let package = listing?.apps.first
        let downloadURL = package?.downloadURL
        Button("Download & Sign", systemImage: "signature") {
            guard let package else { return }
            if let app = libraryApp(for: package.bundleIdentifier) {
                openSigning(app, withTweaks: false, asClone: false)
            } else {
                queuePackage(for: result)
                container.tabs.select(.library)
            }
        }
        .disabled(package == nil || package?.requiresPatreon == true || downloadURL == nil)
        Button("Send to Container", systemImage: "shippingbox") {
            guard let downloadURL else { return }
            container.tabs.requestSandboxImport(downloadURL)
            container.tabs.select(.discover)
        }
        .disabled(package == nil || package?.requiresPatreon == true || downloadURL == nil)
        Button("Choose Version / Source", systemImage: "list.bullet.rectangle") {
            guard let package else { return }
            query = package.bundleIdentifier
            scope = .storeApps
            searchIsPresented = true
        }
        .disabled(package == nil)
    }

    @ViewBuilder
    private func libraryResultActions(for result: SearchFeature.Result) -> some View {
        if let app = libraryApps.first(where: { result.id == "library-\($0.id.uuidString)" }) {
            Button("Sign or Re-sign", systemImage: "signature") {
                openSigning(app, withTweaks: false, asClone: false)
            }
            .disabled(app.resolvedArchiveURL == nil)
            Button("Sign with Tweaks", systemImage: "slider.horizontal.3") {
                openSigning(app, withTweaks: true, asClone: false)
            }
            .disabled(app.resolvedArchiveURL == nil)
            Button("Get as Clone", systemImage: "square.on.square") {
                openSigning(app, withTweaks: false, asClone: true)
            }
            .disabled(app.resolvedArchiveURL == nil)
            Button("Send to Container", systemImage: "shippingbox") {
                requestSandboxInstall(for: app)
            }
            if let archiveURL = app.resolvedArchiveURL {
                Button("Download Raw IPA", systemImage: "arrow.down.to.line") {
                    _ = container.downloads.enqueue(name: app.name, from: archiveURL)
                }
            }
            Button("Copy Bundle ID", systemImage: "doc.on.doc") {
                UIPasteboard.general.string = app.bundleIdentifier
            }
            Button("Notify on Update", systemImage: "bell.badge") {
                toggleUpdateAlert(app.bundleIdentifier)
            }
        }
    }

    func catalogListing(for bundleIdentifier: String) -> GroupedAppListing? {
        SourceFeedParser().groupAppsByBundleID(cachedApps.map(\.storefrontPackage))
            .first { $0.bundleIdentifier.caseInsensitiveCompare(bundleIdentifier) == .orderedSame }
    }

    func applyPendingSearchQuery() {
        guard !container.tabs.searchQuery.isEmpty else { return }
        query = container.tabs.searchQuery
        scope = .library
        searchIsPresented = true
        container.tabs.searchQuery = ""
    }

    func recordSearch() {
        let value = normalizedQuery
        guard !value.isEmpty else { return }
        let filtered = recentQueries.filter { $0.localizedCaseInsensitiveCompare(value) != .orderedSame }
        recentQueriesStorage = ([value] + filtered).prefix(8).joined(separator: "\n")
    }

    func removeRecentSearch(_ value: String) {
        recentQueriesStorage = recentQueries
            .filter { $0.localizedCaseInsensitiveCompare(value) != .orderedSame }
            .joined(separator: "\n")
    }

}
