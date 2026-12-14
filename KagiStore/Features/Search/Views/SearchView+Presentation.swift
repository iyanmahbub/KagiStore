// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreNetwork
import Storage
import SwiftData
import SwiftUI

extension SearchView {
    private var cacheStatusTitle: String {
        if connectivity.isConnected { return "Live Catalog" }
        return cachedApps.isEmpty ? "No Offline Catalog Yet" : "Offline Cache Ready"
    }

    var cacheStatus: some View {
        Section {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(cacheStatusTitle)
                        .font(.caption.weight(.semibold))
                    Text("\(cachedApps.count) cached apps · results update as you type")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: connectivity.isConnected ? "dot.radiowaves.left.and.right" : "internaldrive")
                    .foregroundStyle(connectivity.isConnected ? Color.green : Color.secondary)
            }
        }
        .listRowSeparator(.hidden)
    }

    var searchFilters: some View {
        Section {
            HStack {
                Menu {
                    Button("All Sources") { filters.sourceID = nil; filters.pinnedSourcesOnly = false }
                    Button("Pinned Sources") { filters.sourceID = nil; filters.pinnedSourcesOnly = true }
                    ForEach(sources) { source in
                        Button {
                            filters.sourceID = source.id
                            filters.pinnedSourcesOnly = false
                        } label: {
                            Label(source.name, systemImage: source.isFavorite ? "pin.fill" : "shippingbox")
                        }
                    }
                } label: {
                    Label(sourceFilterTitle, systemImage: "line.3.horizontal.decrease.circle")
                        .lineLimit(1)
                }
                Spacer()
                Menu {
                    ForEach(UniversalSearchSort.allCases, id: \.self) { sort in
                        Button(sort.title) { filters.sort = sort }
                    }
                } label: {
                    Label(filters.sort.title, systemImage: "arrow.up.arrow.down")
                }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    filterChip("Free Apple ID Ready", isOn: filters.freeAccountReady) {
                        filters.freeAccountReady.toggle()
                    }
                    filterChip("Official Stock", isOn: filters.officialStockOnly) {
                        filters.officialStockOnly.toggle()
                    }
                    filterChip("Tweaked", isOn: filters.tweakedOnly) {
                        filters.tweakedOnly.toggle()
                    }
                    filterChip("Stock", isOn: filters.stockOnly) { filters.stockOnly.toggle() }
                    filterChip("Size < 100 MB", isOn: filters.under100MB) { filters.under100MB.toggle() }
                    filterChip("Supports iOS 17", isOn: filters.compatibleWithIOS17) {
                        filters.compatibleWithIOS17.toggle()
                    }
                }
            }
        }
        .listRowSeparator(.hidden)
    }

    private func filterChip(_ title: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(isOn ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.1), in: Capsule())
                .overlay { Capsule().strokeBorder(isOn ? Color.accentColor.opacity(0.4) : .clear) }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    var sourceFilterTitle: String {
        if filters.pinnedSourcesOnly { return "Pinned Sources" }
        guard let id = filters.sourceID, let source = sources.first(where: { $0.id == id }) else {
            return "All Sources"
        }
        return source.name
    }

    @ViewBuilder
    var intentActionCard: some View {
        switch searchIntent {
        case .package(let url, let fileExtension):
            Section("Direct Package") {
                Label(url.lastPathComponent, systemImage: "doc.zipper")
                Button("Download & Import Package", systemImage: "arrow.down.circle.fill") {
                    enqueueDirectPackage(url, fileExtension: fileExtension)
                }
            }
        case .repositoryFeed(let url):
            Section("Repository Feed") {
                Label(url.absoluteString, systemImage: "antenna.radiowaves.left.and.right")
                    .lineLimit(2)
                    .textSelection(.enabled)
                Button("Add Repository to Sources", systemImage: "plus.circle.fill") {
                    addRepository(url)
                }
            }
        case .appStore(let url, let appID, _):
            if let listing = appStoreListing(for: url, appID: appID) {
                Section("Matched Store Listing") {
                    NavigationLink {
                        AppDetailView(listing: listing, container: container, manager: container.downloads)
                    } label: {
                        Label(listing.apps.first?.name ?? listing.bundleIdentifier, systemImage: "app.fill")
                    }
                }
            } else {
                Section("App Store Link") {
                    Label("No matching configured source listing", systemImage: "magnifyingglass")
                        .foregroundStyle(.secondary)
                }
            }
        case .release(let owner, let repository):
            Section("Latest Release · \(owner)/\(repository)") {
                if let releaseLookup,
                   releaseLookup.owner.caseInsensitiveCompare(owner) == .orderedSame,
                   releaseLookup.repository.caseInsensitiveCompare(repository) == .orderedSame {
                    LabeledContent(releaseLookup.title, value: releaseLookup.tagName)
                    Text(releaseLookup.notes.isEmpty ? "No release notes were provided." : releaseLookup.notes)
                        .font(.caption)
                        .lineLimit(4)
                    Button("Download \(releaseLookup.asset.name)", systemImage: "arrow.down.circle.fill") {
                        _ = container.downloads.enqueue(
                            name: releaseLookup.title,
                            from: releaseLookup.asset.downloadURL,
                            fileName: releaseLookup.asset.name
                        )
                    }
                } else {
                    Button {
                        Task { await resolveLatestRelease(owner: owner, repository: repository) }
                    } label: {
                        Label(
                            isResolvingRelease ? "Looking Up Release…" : "Look Up Latest Release",
                            systemImage: "arrow.clockwise"
                        )
                    }
                    .disabled(isResolvingRelease)
                }
                if let intentError { Text(intentError).font(.caption).foregroundStyle(.red) }
            }
        case .text:
            EmptyView()
        }
    }

    func searchResultRow(_ result: SearchFeature.Result) -> some View {
        HStack(spacing: 10) {
            NavigationLink {
                destination(for: result)
            } label: {
                SearchResultRow(result: result, showsDeveloperName: false)
            }
            .buttonStyle(.plain)
            if let developerName = result.developerName, result.kind == .catalogApp {
                Button {
                    query = developerName
                    scope = .storeApps
                    searchIsPresented = true
                } label: {
                    Text(developerName)
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                        .foregroundStyle(.tint)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("More by \(developerName)")
            }
            if result.kind == .catalogApp {
                OneViewInstallButton(
                    stage: installStage(for: result),
                    install: { queuePackage(for: result) },
                    cancel: { cancelPackage(for: result) },
                    open: { openLibrary(for: result) }
                )
                .scaleEffect(0.82)
            }
        }
        .contextMenu { resultActions(for: result) }
    }

    var scopePicker: some View {
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(SearchFeature.Scope.primaryCases) { item in
                        Button {
                            scope = item
                        } label: {
                            Label(item.title, systemImage: item.symbol)
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .foregroundStyle(scope == item ? Color.white : Color.primary)
                                .background(
                                    scope == item ? Color.accentColor : Color.secondary.opacity(0.12),
                                    in: Capsule()
                                )
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(scope == item ? .isSelected : [])
                    }
                }
                .padding(.vertical, 2)
            }
            .scrollClipDisabledIfAvailable()
        }
        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
        .listRowSeparator(.hidden)
    }

    var emptySearchContent: some View {
        Group {
            Section {
                ContentUnavailableView(
                    "Search KagiStore",
                    systemImage: "magnifyingglass",
                    description: Text("Search your configured sources and local Library, even offline.")
                )
            }
            if !recentQueries.isEmpty {
                Section {
                    HStack {
                        Text("Recent Searches")
                            .font(.headline)
                        Spacer()
                        Button("Clear All", role: .destructive) { recentQueriesStorage = "" }
                            .font(.caption)
                    }
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(recentQueries, id: \.self) { value in
                                HStack(spacing: 4) {
                                    Button(value) { query = value; searchIsPresented = true }
                                        .buttonStyle(.plain)
                                    Button {
                                        removeRecentSearch(value)
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("Remove recent search: \(value)")
                                }
                                .font(.caption.weight(.medium))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(Color.secondary.opacity(0.1), in: Capsule())
                            }
                        }
                    }
                }
            }
            if !keywordAlerts.isEmpty {
                Section("Saved Keyword Watchlist") {
                    Text("We’ll notify you when a matching app appears in refreshed sources.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(keywordAlerts, id: \.self) { term in
                                HStack(spacing: 5) {
                                    Label(term, systemImage: "bell.badge.fill")
                                    Button { removeKeywordAlert(term) } label: {
                                        Image(systemName: "xmark")
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("Remove keyword alert: \(term)")
                                }
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(Color.accentColor.opacity(0.12), in: Capsule())
                            }
                        }
                    }
                }
            }
            Section("Browse Categories") {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 9) {
                    ForEach(searchCategories, id: \.self) { category in
                        Button {
                            scope = category == "Tweaks" ? .tweaks : .storeApps
                            query = category
                            searchIsPresented = true
                        } label: {
                            Label(category, systemImage: categorySymbol(category))
                                .font(.caption.weight(.semibold))
                                .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
                                .padding(.horizontal, 10)
                                .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            if !trendingListings.isEmpty {
                Section("Trending Across Your Sources") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 14) {
                            ForEach(trendingListings) { listing in
                                NavigationLink {
                                    AppDetailView(
                                        listing: listing,
                                        container: container,
                                        manager: container.downloads
                                    )
                                } label: {
                                    AppStoreCard(listing: listing)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
        }
    }

    private var searchCategories: [String] {
        ["Emulators", "Utilities", "Social", "Entertainment", "Developer Tools", "Tweaks", "Open Source"]
    }

    var keywordAlerts: [String] {
        keywordAlertsStorage.split(separator: "\n").map(String.init)
    }

    private var trendingListings: [GroupedAppListing] {
        SourceFeedParser().groupAppsByBundleID(cachedApps.map(\.storefrontPackage))
            .sorted { left, right in
                let leftDate = left.apps.first?.releaseDate ?? .distantPast
                let rightDate = right.apps.first?.releaseDate ?? .distantPast
                if leftDate != rightDate { return leftDate > rightDate }
                return left.bundleIdentifier.localizedStandardCompare(right.bundleIdentifier) == .orderedAscending
            }
            .prefix(8)
            .map { $0 }
    }

    private func categorySymbol(_ category: String) -> String {
        switch category {
        case "Emulators": "gamecontroller"
        case "Utilities": "wrench.and.screwdriver"
        case "Social": "person.2"
        case "Entertainment": "play.rectangle"
        case "Developer Tools": "hammer"
        case "Tweaks": "slider.horizontal.3"
        default: "chevron.left.forwardslash.chevron.right"
        }
    }

}
