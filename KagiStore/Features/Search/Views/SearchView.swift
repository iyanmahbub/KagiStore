// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreNetwork
import Storage
import SwiftData
import SwiftUI

/// Unified local search across Discover, Library, tweaks, identities, and Settings.
struct SearchView: View {
    let container: AppContainer

    @Query(sort: \StoredRepoSource.name) private var sources: [StoredRepoSource]
    @Query(sort: \StoredDiscoverApp.updatedAt, order: .reverse) private var cachedApps: [StoredDiscoverApp]
    @Query(sort: \StoredLibraryApp.name) private var libraryApps: [StoredLibraryApp]
    @Query(sort: \StoredTweak.name) private var tweaks: [StoredTweak]
    @Query(sort: \StoredCertificate.name) private var certificates: [StoredCertificate]
    @Query(sort: \StoredAppleIDAccount.appleIDEmail) private var accounts: [StoredAppleIDAccount]

    @State private var query = ""
    @State private var scope: SearchFeature.Scope = .all
    @State private var appToSign: StoredLibraryApp?
    @State private var searchIsPresented = false
    @AppStorage("searchRecentQueries") private var recentQueriesStorage = ""

    private var normalizedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var recentQueries: [String] {
        recentQueriesStorage
            .split(separator: "\n")
            .map(String.init)
            .filter { !$0.isEmpty }
    }

    private var results: [SearchFeature.Result] {
        SearchIndex(
            sources: sources,
            cachedApps: cachedApps,
            libraryApps: libraryApps,
            tweaks: tweaks,
            certificates: certificates,
            accounts: accounts,
            query: normalizedQuery,
            scope: scope
        ).results
    }

    var body: some View {
        List {
            scopePicker
            if normalizedQuery.isEmpty {
                emptySearchContent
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
        .listStyle(.insetGrouped)
        .navigationTitle("Search")
        .searchable(
            text: $query,
            isPresented: $searchIsPresented,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "Apps, sources, identities, settings"
        )
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .onSubmit(of: .search, recordSearch)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    if !normalizedQuery.isEmpty {
                        Button("Save Recent Search", systemImage: "clock") { recordSearch() }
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
            }
        }
        .sheet(item: $appToSign) { app in
            SigningSheetView(app: app, container: container)
        }
        .onAppear {
            if container.tabs.selection == .search || container.tabs.searchPresented {
                searchIsPresented = true
            }
            applyPendingSearchQuery()
        }
        .onChange(of: container.tabs.selection) { _, selectedTab in
            if selectedTab == .search { searchIsPresented = true }
        }
        .onChange(of: container.tabs.searchQuery) { _, _ in
            applyPendingSearchQuery()
        }
    }

    private var scopePicker: some View {
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(SearchFeature.Scope.allCases) { item in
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

    @ViewBuilder
    private var emptySearchContent: some View {
        Section {
            ContentUnavailableView(
                "Search KagiStore",
                systemImage: "magnifyingglass",
                description: Text(
                    "Find repository apps, Library items, tweaks, certificates, Apple IDs, and Settings."
                )
            )
        }
        if !recentQueries.isEmpty {
            Section("Recent Searches") {
                ForEach(recentQueries, id: \.self) { recentQuery in
                    Button {
                        query = recentQuery
                        searchIsPresented = true
                    } label: {
                        Label(recentQuery, systemImage: "clock.arrow.circlepath")
                            .foregroundStyle(.primary)
                    }
                    .swipeActions {
                        Button("Remove", systemImage: "trash", role: .destructive) {
                            removeRecentSearch(recentQuery)
                        }
                    }
                }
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
            if let app = libraryApps.first(where: { result.id == "library-\($0.id.uuidString)" }) {
                Button("Sign or Re-sign", systemImage: "signature") { appToSign = app }
                    .disabled(app.archiveURL == nil && app.originalArchiveURL == nil)
            }
        case .tweak:
            Button("Open Studio", systemImage: "slider.horizontal.3") {
                container.tabs.studioPresented = true
            }
        case .repository:
            Button("Open Discover", systemImage: "safari") { container.tabs.select(.discover) }
        case .certificate, .account:
            Button("Open Certificates", systemImage: "checkmark.seal") {
                container.tabs.select(.certificates)
            }
        case .setting:
            Button("Open Settings", systemImage: "gearshape") { container.tabs.settingsPresented = true }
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
        searchIsPresented = true
        container.tabs.searchQuery = ""
    }

    private func recordSearch() {
        let value = normalizedQuery
        guard !value.isEmpty else { return }
        let filtered = recentQueries.filter { $0.localizedCaseInsensitiveCompare(value) != .orderedSame }
        recentQueriesStorage = ([value] + filtered).prefix(8).joined(separator: "\n")
    }

    private func removeRecentSearch(_ value: String) {
        recentQueriesStorage = recentQueries
            .filter { $0.localizedCaseInsensitiveCompare(value) != .orderedSame }
            .joined(separator: "\n")
    }

}

private extension SearchView {
    @ViewBuilder
    func destination(for result: SearchFeature.Result) -> some View {
        switch result.kind {
        case .catalogApp: catalogDestination(for: result)
        case .libraryApp: libraryDestination(for: result)
        case .tweak: tweakDestination(for: result)
        case .repository: sourceDestination(for: result)
        case .certificate: certificateDestination(for: result)
        case .account: accountDestination(for: result)
        case .setting: settingsDestination(for: result)
        }
    }

    @ViewBuilder
    private func catalogDestination(for result: SearchFeature.Result) -> some View {
        if let bundleIdentifier = result.bundleIdentifier,
           let listing = catalogListing(for: bundleIdentifier) {
            AppDetailView(listing: listing, container: container, manager: container.downloads)
        } else {
            ContentUnavailableView("App no longer available", systemImage: "app.dashed")
        }
    }

    @ViewBuilder
    private func libraryDestination(for result: SearchFeature.Result) -> some View {
        if let app = libraryApps.first(where: { result.id == "library-\($0.id.uuidString)" }) {
            LibrarySearchResultView(app: app, container: container)
        } else {
            ContentUnavailableView("App no longer in Library", systemImage: "square.stack")
        }
    }

    @ViewBuilder
    private func tweakDestination(for result: SearchFeature.Result) -> some View {
        if let tweak = tweaks.first(where: { result.id == "tweak-\($0.id.uuidString)" }) {
            TweakDetailView(tweak: tweak, container: container)
        } else {
            ContentUnavailableView("Tweak no longer available", systemImage: "slider.horizontal.3")
        }
    }

    @ViewBuilder
    private func sourceDestination(for result: SearchFeature.Result) -> some View {
        if let sourceID = result.context.flatMap(UUID.init(uuidString:)),
           let source = sources.first(where: { $0.id == sourceID }) {
            SourceDetailView(source: source)
        } else {
            ContentUnavailableView("Source no longer available", systemImage: "antenna.radiowaves.left.and.right")
        }
    }

    @ViewBuilder
    private func certificateDestination(for result: SearchFeature.Result) -> some View {
        if let certificate = certificates.first(where: { result.id == "certificate-\($0.id.uuidString)" }) {
            CertificateDetailView(certificate: certificate, container: container)
        } else {
            ContentUnavailableView("Identity no longer available", systemImage: "checkmark.seal")
        }
    }

    @ViewBuilder
    private func accountDestination(for result: SearchFeature.Result) -> some View {
        if let account = accounts.first(where: { result.id == "account-\($0.id.uuidString)" }) {
            AccountSearchDestination(account: account, container: container)
        } else {
            ContentUnavailableView("Account no longer available", systemImage: "person.crop.circle")
        }
    }

    @ViewBuilder
    private func settingsDestination(for result: SearchFeature.Result) -> some View {
        if let group = result.context.flatMap(SettingsGroup.init(rawValue:)) {
            SearchSettingsDestination(container: container, group: group)
        } else {
            ContentUnavailableView("Setting no longer available", systemImage: "gearshape")
        }
    }
}

private struct AccountSearchDestination: View {
    let account: StoredAppleIDAccount
    let container: AppContainer

    private var remainingWeeklyIDs: Int {
        max(0, account.maxWeeklyAppIDs - account.registeredAppIDCount)
    }

    var body: some View {
        List {
            Section("Free Apple ID") {
                AppleIDAccountRow(account: account)
            }
            Section("Account Health") {
                LabeledContent("Team", value: account.teamName)
                LabeledContent("Team ID", value: account.teamIdentifier)
                LabeledContent("App IDs registered", value: "\(account.registeredAppIDCount)")
                LabeledContent("Weekly capacity remaining", value: "\(remainingWeeklyIDs)")
                LabeledContent(
                    "Certificate expires",
                    value: account.expirationDate.formatted(date: .abbreviated, time: .omitted)
                )
            }
            Section {
                Button("Manage Certificates & Accounts", systemImage: "checkmark.seal") {
                    container.tabs.select(.certificates)
                }
            }
        }
        .navigationTitle(account.appleIDEmail)
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct SearchSettingsDestination: View {
    let container: AppContainer
    let group: SettingsGroup

    @State private var logEntries: [String] = []
    @State private var logExportURL: URL?
    @State private var showingLogs = false

    var body: some View {
        SettingsGroupDetailView(
            group: group,
            container: container,
            logEntries: $logEntries,
            logExportURL: $logExportURL,
            showingLogs: $showingLogs
        )
    }
}

private extension View {
    @ViewBuilder
    func scrollClipDisabledIfAvailable() -> some View {
        if #available(iOS 17.0, *) {
            scrollClipDisabled()
        } else {
            self
        }
    }
}
