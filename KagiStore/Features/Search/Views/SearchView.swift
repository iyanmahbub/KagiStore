// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreNetwork
import Storage
import SwiftData
import SwiftUI

/// Search domain entry point.
public enum SearchFeature {
    /// The kind of search result.
    public enum ResultKind: String, Hashable {
        case catalogApp, libraryApp, tweak
    }

    /// Which corpus the query runs against.
    public enum Scope: String, CaseIterable, Identifiable {
        case catalog, library, tweaks

        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .catalog: "Catalog"
            case .library: "Library"
            case .tweaks: "Tweaks"
            }
        }
        public var symbol: String {
            switch self {
            case .catalog: "safari"
            case .library: "square.stack"
            case .tweaks: "slider.horizontal.3"
            }
        }
    }

    /// A single ranked result with enough context to navigate.
    public struct Result: Identifiable, Hashable {
        public let id: String
        public let kind: ResultKind
        public let title: String
        public let subtitle: String
        public let bundleIdentifier: String?
        public let version: String?

        public init(
            id: String,
            kind: ResultKind,
            title: String,
            subtitle: String,
            bundleIdentifier: String? = nil,
            version: String? = nil
        ) {
            self.id = id
            self.kind = kind
            self.title = title
            self.subtitle = subtitle
            self.bundleIdentifier = bundleIdentifier
            self.version = version
        }

        var symbol: String {
            switch kind {
            case .catalogApp: "safari"
            case .libraryApp: "square.stack"
            case .tweak: "slider.horizontal.3"
            }
        }
    }
}

/// Cross-corpus search over cached catalog entries, the library, and the tweak vault.
struct SearchView: View {
    let container: AppContainer

    @Query(sort: \StoredDiscoverApp.name) private var cachedApps: [StoredDiscoverApp]
    @Query(sort: \StoredLibraryApp.name) private var libraryApps: [StoredLibraryApp]
    @Query(sort: \StoredTweak.name) private var tweaks: [StoredTweak]

    @State private var query = ""
    @State private var scope: SearchFeature.Scope = .catalog
    @State private var appToSign: StoredLibraryApp?

    private var normalizedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var results: [SearchFeature.Result] {
        guard normalizedQuery.count >= 1 else { return [] }
        switch scope {
        case .catalog:
            return cachedApps.compactMap { app in
                guard matches(app.name) || matches(app.bundleIdentifier) else { return nil }
                return SearchFeature.Result(
                    id: app.id.uuidString,
                    kind: .catalogApp,
                    title: app.name,
                    subtitle: app.bundleIdentifier,
                    bundleIdentifier: app.bundleIdentifier,
                    version: app.version
                )
            }
        case .library:
            return libraryApps.compactMap { app in
                guard matches(app.name) || matches(app.bundleIdentifier) else { return nil }
                return SearchFeature.Result(
                    id: app.id.uuidString,
                    kind: .libraryApp,
                    title: app.name,
                    subtitle: "\(app.bundleIdentifier) · \(app.originKind)",
                    bundleIdentifier: app.bundleIdentifier,
                    version: app.version
                )
            }
        case .tweaks:
            return tweaks.compactMap { tweak in
                guard matches(tweak.name) || matches(tweak.kindRaw) else { return nil }
                return SearchFeature.Result(
                    id: tweak.id.uuidString,
                    kind: .tweak,
                    title: tweak.name,
                    subtitle: tweak.kindRaw.capitalized,
                    version: tweak.architectures.first
                )
            }
        }
    }

    var body: some View {
        List {
            Section {
                Picker("Scope", selection: $scope) {
                    ForEach(SearchFeature.Scope.allCases) { item in
                        Label(item.title, systemImage: item.symbol).tag(item)
                    }
                }
                .pickerStyle(.segmented)
            }

            if normalizedQuery.isEmpty {
                Section {
                    ContentUnavailableView(
                        "Search KagiStore",
                        systemImage: "magnifyingglass",
                        description: Text(
                            "Find apps in your sources, apps already in your library, "
                                + "and tweaks in the vault."
                        )
                    )
                }
            } else if results.isEmpty {
                Section {
                    ContentUnavailableView.search(text: normalizedQuery)
                }
            } else {
                Section("\(results.count) result\(results.count == 1 ? "" : "s")") {
                    ForEach(results) { result in
                        NavigationLink {
                            destination(for: result)
                        } label: {
                            SearchResultRow(result: result)
                        }
                        .contextMenu {
                            resultActions(for: result)
                        }
                    }
                }
            }
        }
        .navigationTitle("Search")
        .searchable(
            text: $query,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "Apps, bundles, tweaks"
        )
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    ForEach(SearchFeature.Scope.allCases) { item in
                        Button(item.title, systemImage: item.symbol) { scope = item }
                    }
                    if !normalizedQuery.isEmpty {
                        Button("Clear Search", systemImage: "xmark.circle") { query = "" }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel("Search actions")
            }
        }
        .sheet(item: $appToSign) { app in
            SigningSheetView(app: app, container: container)
        }
        .onAppear(perform: applyPendingSearchQuery)
        .onChange(of: container.tabs.searchQuery) { _, _ in
            applyPendingSearchQuery()
        }
    }

    @ViewBuilder
    private func destination(for result: SearchFeature.Result) -> some View {
        switch result.kind {
        case .catalogApp:
            if let bundleIdentifier = result.bundleIdentifier,
               let listing = catalogListing(for: bundleIdentifier) {
                AppDetailView(listing: listing, container: container, manager: container.downloads)
            } else {
                ContentUnavailableView("App no longer available", systemImage: "app.dashed")
            }
        case .libraryApp:
            if let app = libraryApps.first(where: { $0.id.uuidString == result.id }) {
                LibrarySearchResultView(app: app, container: container)
            } else {
                ContentUnavailableView("App no longer in Library", systemImage: "square.stack")
            }
        case .tweak:
            if let tweak = tweaks.first(where: { $0.id.uuidString == result.id }) {
                TweakDetailView(tweak: tweak, container: container)
            } else {
                ContentUnavailableView("Tweak no longer available", systemImage: "slider.horizontal.3")
            }
        }
    }

    @ViewBuilder
    private func resultActions(for result: SearchFeature.Result) -> some View {
        switch result.kind {
        case .catalogApp:
            if let bundleIdentifier = result.bundleIdentifier,
               let package = catalogListing(for: bundleIdentifier)?.apps.first,
               let downloadURL = package.downloadURL {
                Button("Download", systemImage: "arrow.down.circle") {
                    _ = container.downloads.enqueue(name: package.name, from: downloadURL)
                }
            }
        case .libraryApp:
            if let app = libraryApps.first(where: { $0.id.uuidString == result.id }) {
                Button("Sign or Re-sign", systemImage: "signature") { appToSign = app }
                    .disabled(app.archiveURL == nil && app.originalArchiveURL == nil)
            }
        case .tweak:
            Button("Open Studio", systemImage: "slider.horizontal.3") {
                container.tabs.studioPresented = true
            }
        }
    }

    private func catalogListing(for bundleIdentifier: String) -> GroupedAppListing? {
        let matches = cachedApps.filter {
            $0.bundleIdentifier.caseInsensitiveCompare(bundleIdentifier) == .orderedSame
        }
        guard let first = matches.first else { return nil }
        let packages = matches.map { app in
            AppPackage(
                id: app.id,
                name: app.name,
                bundleIdentifier: app.bundleIdentifier,
                version: app.version,
                downloadURL: app.downloadURL,
                iconURL: app.iconURL,
                sourceID: app.sourceID
            )
        }
        return GroupedAppListing(bundleIdentifier: first.bundleIdentifier.lowercased(), apps: packages)
    }

    private func applyPendingSearchQuery() {
        guard !container.tabs.searchQuery.isEmpty else { return }
        query = container.tabs.searchQuery
        scope = .library
        container.tabs.searchQuery = ""
    }

    private func matches(_ value: String) -> Bool {
        value.localizedCaseInsensitiveContains(normalizedQuery)
    }
}
