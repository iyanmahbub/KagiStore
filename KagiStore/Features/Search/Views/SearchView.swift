// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreNetwork
import Signing
import Storage
import SwiftData
import SwiftUI
import UIKit

/// Unified local search across Discover, Library, tweaks, identities, and Settings.
struct SearchView: View {
    let container: AppContainer
    @Environment(\.modelContext) var modelContext

    @Query(sort: \StoredRepoSource.name) var sources: [StoredRepoSource]
    @Query(sort: \StoredDiscoverApp.updatedAt, order: .reverse) var cachedApps: [StoredDiscoverApp]
    @Query(sort: \StoredLibraryApp.name) var libraryApps: [StoredLibraryApp]
    @Query(sort: \StoredTweak.name) var tweaks: [StoredTweak]
    @Query(sort: \StoredRepoNews.date, order: .reverse) var cachedNews: [StoredRepoNews]
    @Query(sort: \StoredCertificate.name) var certificates: [StoredCertificate]
    @Query(sort: \StoredAppleIDAccount.appleIDEmail) var accounts: [StoredAppleIDAccount]

    @State var query = ""
    @State var scope: SearchFeature.Scope = .all
    @State var appToSign: StoredLibraryApp?
    @State var signingWithTweaks = false
    @State var signingAsClone = false
    @State var searchIsPresented = false
    @State var newsSectionExpanded = false
    @State var universalMatches: [UniversalSearchResult] = []
    @State var searchDocuments: [UniversalSearchDocument] = []
    @State var cachedDocumentSignature = ""
    @State var localSearchResults: [SearchFeature.Result] = []
    @State var universalSearchEngine = UniversalSearchEngine()
    @State var filters = UniversalSearchFilters()
    @State var connectivity = CellularDownloadMonitor()
    @State var showingCellularConfirmation = false
    @State var showingAppStoreHistoryLookup = false
    @State var pendingPackage: AppPackage?
    @AppStorage("discover.deferredWiFiPackages.v1") var wifiDeferredStorage = ""
    @State var releaseLookup: RepositoryRelease?
    @State var isResolvingRelease = false
    @State var intentError: String?
    @State var intentResolver = SearchIntentResolver()
    @State var releaseResolver = RepositoryReleaseResolver()
    @AppStorage("searchRecentQueries") var recentQueriesStorage = ""
    @AppStorage("search.keywordAlerts") var keywordAlertsStorage = ""
    @AppStorage(DiscoverPreferenceStore.alertsKey) var updateAlertsStorage = ""

    var normalizedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var orderedScopeOptions: [SearchFeature.Scope] {
        guard scope != .all else { return SearchFeature.Scope.primaryCases }
        return [scope, .all] + SearchFeature.Scope.primaryCases.filter { $0 != scope && $0 != .all }
    }

    var recentQueries: [String] {
        recentQueriesStorage
            .split(separator: "\n")
            .map(String.init)
            .filter { !$0.isEmpty }
    }

    var activeFilters: UniversalSearchFilters {
        var value = filters
        value.scope = switch scope {
        case .library: .library
        case .tweaks: .tweaks
        case .news: .news
        case .storeApps: .catalog
        case .all, .identities, .settings: .all
        }
        return value
    }

    var searchDocumentsInputSignature: String {
        let catalogRevision = cachedApps.map {
            "\($0.id):\($0.name):\($0.bundleIdentifier):\($0.version):"
                + "\($0.updatedAt.timeIntervalSince1970):\($0.sourceID):"
                + "\($0.developerName ?? ""):\($0.subtitle ?? ""):\($0.appDescription ?? ""):"
                + "\($0.releaseDate?.timeIntervalSince1970 ?? 0):\($0.fileSizeBytes ?? 0):"
                + "\($0.minimumOSVersion ?? ""):\($0.isFreeAccountCompatible ?? false):\($0.isTweaked ?? false):"
                + "\($0.iconURL?.absoluteString ?? ""):\($0.downloadURL?.absoluteString ?? ""):\($0.category ?? ""):"
                + "\($0.appStoreID ?? ""):\($0.appStoreURL?.absoluteString ?? "")"
        }.joined(separator: ",")
        let libraryRevision = libraryApps.map {
            "\($0.id):\($0.name):\($0.bundleIdentifier):\($0.version):"
                + "\($0.addedAt.timeIntervalSince1970):\($0.originKind):\($0.injectedTweakNames)"
        }.joined(separator: ",")
        let tweakRevision = tweaks.map {
            "\($0.id):\($0.name):\($0.kindRaw):\($0.dependencies):\($0.architectures):"
                + "\($0.importedAt.timeIntervalSince1970):\($0.sizeBytes):\($0.fileURL.absoluteString)"
        }.joined(separator: ",")
        let newsRevision = cachedNews.map {
            "\($0.id):\($0.title):\($0.date?.timeIntervalSince1970 ?? 0):\($0.detail ?? ""):"
                + "\($0.sourceID):\($0.sourceName):\($0.appBundleIdentifier ?? ""):\($0.url?.absoluteString ?? "")"
        }.joined(separator: ",")
        let sourceRevision = sources.map {
            "\($0.id):\($0.name):\($0.url.absoluteString):\($0.isFavorite):\($0.isVerifiedOfficial ?? false):"
                + "\($0.lastRefreshedAt.timeIntervalSince1970):\($0.lastRefreshFailed ?? false)"
        }.joined(separator: ",")
        return [catalogRevision, libraryRevision, tweakRevision, newsRevision, sourceRevision].joined(separator: "|")
    }

    var searchTaskKey: String {
        let certificatesKey = certificates.map {
            "\($0.id):\($0.name):\($0.teamName ?? ""):\($0.teamIdentifier ?? ""):"
                + "\($0.serialNumberHex ?? ""):\($0.ocspStatusRaw):\($0.expirationDate?.timeIntervalSince1970 ?? 0):"
                + "\($0.entitlementKeys)"
        }.joined(separator: ",")
        let accountsKey = accounts.map {
            "\($0.id):\($0.appleIDEmail):\($0.teamName):\($0.teamIdentifier):"
                + "\($0.registeredAppIDCount):\($0.maxWeeklyAppIDs)"
        }.joined(separator: ",")
        return [normalizedQuery, scope.rawValue, String(filters.hashValue), searchDocumentsInputSignature,
                certificatesKey, accountsKey].joined(separator: "|")
    }

    var results: [SearchFeature.Result] {
        let indexed = (scope == .identities || scope == .settings)
            ? []
            : universalMatches.map(searchResult(from:))
        return (indexed + localSearchResults).sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
        }
    }

    var searchIntent: SearchIntent {
        intentResolver.resolve(normalizedQuery)
    }

    @ViewBuilder
    private var searchResultsContent: some View {
        if !normalizedQuery.isEmpty {
            searchFilters
            intentActionCard
        }
        if normalizedQuery.isEmpty {
            emptySearchContent
        } else if results.isEmpty {
            Section {
                ContentUnavailableView.search(text: normalizedQuery)
                Button("Save Keyword Alert", systemImage: "bell.badge") {
                    saveKeywordAlert(normalizedQuery)
                }
            }
        } else {
            let appResults = results.filter { $0.kind != .news }
            let newsResults = results.filter { $0.kind == .news }
            if !appResults.isEmpty {
                Section {
                    ForEach(appResults) { result in
                        searchResultRow(result)
                    }
                } header: { Text("\(appResults.count) result\(appResults.count == 1 ? "" : "s")") }
            }
            if !newsResults.isEmpty {
                Section(isExpanded: $newsSectionExpanded) {
                    ForEach(newsResults) { result in
                        searchResultRow(result)
                    }
                } header: { Text("News & Releases") }
            }
        }
    }

    var body: some View {
        List {
            scopePicker
            cacheStatus
            searchResultsContent
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .navigationTitle("Search")
        .searchable(
            text: $query,
            isPresented: $searchIsPresented,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "Apps, sources, Library, tweaks, and news"
        )
        .searchScopes($scope) {
            ForEach(SearchFeature.Scope.primaryCases) { item in
                Text(item.title).tag(item)
            }
        }
        .searchSuggestions {
            let suggestions = recentQueries.filter {
                normalizedQuery.isEmpty || $0.localizedCaseInsensitiveContains(normalizedQuery)
            }
            if !suggestions.isEmpty {
                Section {
                    ForEach(suggestions, id: \.self) { value in
                        Label(value, systemImage: "clock")
                            .searchCompletion(value)
                    }
                } header: {
                    Text("Recent Searches")
                }
            }
        }
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .onSubmit(of: .search, recordSearch)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: 10) {
                    Button {
                        showingAppStoreHistoryLookup = true
                    } label: {
                        Image(systemName: "bag.badge.plus")
                    }
                    .accessibilityLabel("Search App Store versions")
                    Menu {
                        if !normalizedQuery.isEmpty {
                            Button("Save Recent Search", systemImage: "clock") { recordSearch() }
                            Button("Save Keyword Alert", systemImage: "bell.badge") {
                                saveKeywordAlert(normalizedQuery)
                            }
                            Button("Clear Search", systemImage: "xmark.circle") { query = "" }
                        }
                        if !recentQueries.isEmpty {
                            Button("Clear Recent Searches", systemImage: "trash", role: .destructive) {
                                recentQueriesStorage = ""
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("Search actions")
                    ProfileAvatarButton {
                        container.tabs.settingsPresented = true
                    }
                    .accessibilityIdentifier("search.settings")
                }
            }
        }
        .sheet(isPresented: $showingAppStoreHistoryLookup) {
            AppStoreHistoryLookupSheet(downloads: container.downloads)
        }
        .sheet(item: $appToSign) { app in
            SigningSheetView(
                app: app,
                container: container,
                startsWithAppCloner: signingAsClone,
                startsWithTweaks: signingWithTweaks
            )
        }
        .alert("Large Download", isPresented: $showingCellularConfirmation) {
            Button("Download on Cellular", role: .destructive) { confirmPackageDownload() }
            Button("Wait for Wi-Fi") { deferPackageUntilWiFi() }
            Button("Cancel", role: .cancel) { pendingPackage = nil }
        } message: {
            Text("This package is larger than 200 MB. You can download now or wait for Wi-Fi.")
        }
        .task(id: searchTaskKey) {
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }
            await refreshUniversalSearch()
        }
        .onAppear {
            connectivity.start()
            if container.tabs.searchPresented {
                scope = container.tabs.searchScope
                searchIsPresented = true
            } else if container.tabs.selection == .search {
                scope = container.tabs.searchScope
                searchIsPresented = true
            }
            applyPendingSearchQuery()
        }
        .onChange(of: scope) { _, newScope in
            container.tabs.searchScope = newScope
        }
        .onDisappear { connectivity.stop() }
        .onChange(of: connectivity.isUsingWiFi) { _, isOnWiFi in
            if isOnWiFi { enqueueWiFiDeferredPackage() }
        }
        .onChange(of: container.tabs.selection) { _, selectedTab in
            if selectedTab == .search { searchIsPresented = true }
        }
        .onChange(of: container.tabs.searchQuery) { _, _ in
            applyPendingSearchQuery()
        }
    }

}
