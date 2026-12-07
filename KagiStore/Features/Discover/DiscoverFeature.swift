// Copyright (c) KagiStore. All rights reserved.

import CoreDomain
import CoreInfrastructure
import Foundation
import SwiftData
import SwiftUI

/// The repository storefront, its source tools, and the combined news feed.
struct DiscoverView: View {
    let container: AppContainer
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \StoredRepoSource.name) private var sources: [StoredRepoSource]
    @Query(sort: \StoredDiscoverApp.updatedAt, order: .reverse) private var cachedApps: [StoredDiscoverApp]
    @Query(sort: \StoredRepoNews.date, order: .reverse) private var cachedNews: [StoredRepoNews]
    @State private var searchText = ""
    @State private var showingAddSource = false
    @State private var selectedApp: GroupedAppListing?
    @State private var isRefreshing = false
    @State private var refreshMessage: String?

    private var appGroups: [GroupedAppListing] {
        let packages = cachedApps.map {
            AppPackage(id: $0.id, name: $0.name, bundleIdentifier: $0.bundleIdentifier, version: $0.version, downloadURL: $0.downloadURL, sourceID: $0.sourceID)
        }
        return SourceFeedParser().groupAppsByBundleID(packages).filter { group in
            searchText.isEmpty || group.apps.first?.name.localizedCaseInsensitiveContains(searchText) == true || group.bundleIdentifier.localizedCaseInsensitiveContains(searchText)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                featuredSection
                appSection(title: "New & Updated", apps: Array(appGroups.prefix(8)))
                appSection(title: "Recently Added", apps: Array(appGroups.suffix(8).reversed()))
                categorySection
                NewsFeedView(items: cachedNews)
                SourceListView(sources: sources, onRefresh: refreshSources)
            }
            .padding(.vertical)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Discover")
        .searchable(text: $searchText, prompt: "Apps, sources, and bundles")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showingAddSource = true } label: { Image(systemName: "plus") }
                    .accessibilityLabel("Add repository source")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { Task { await refreshSources() } } label: {
                    if isRefreshing { ProgressView() } else { Image(systemName: "arrow.clockwise") }
                }
                .disabled(isRefreshing || sources.isEmpty)
                .accessibilityLabel("Refresh repository sources")
            }
        }
        .overlay(alignment: .bottom) {
            if container.downloads.activeCount > 0 {
                ActiveDownloadsPill(manager: container.downloads)
                    .padding(.bottom, 12)
            }
        }
        .sheet(isPresented: $showingAddSource) {
            AddSourceSheet { name, url in
                modelContext.insert(StoredRepoSource(name: name, url: url))
                Task { await refreshSources() }
            }
        }
        .sheet(item: $selectedApp) { app in
            NavigationStack { AppDetailView(listing: app, manager: container.downloads) }
        }
        .task { seedCuratedSourcesIfNeeded() }
        .refreshable { await refreshSources() }
        .alert("Repository refresh", isPresented: Binding(
            get: { refreshMessage != nil },
            set: { if !$0 { refreshMessage = nil } }
        )) {
            Button("OK", role: .cancel) { refreshMessage = nil }
        } message: { Text(refreshMessage ?? "") }
    }

    private var featuredSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Featured").font(.title2.bold()).padding(.horizontal)
            if !appGroups.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 14) {
                        ForEach(Array(appGroups.prefix(5))) { featured in
                            Button { selectedApp = featured } label: {
                                VStack(alignment: .leading, spacing: 10) {
                                    Image(systemName: "sparkles").font(.largeTitle).foregroundStyle(.white)
                                    Text(featured.apps.first?.name ?? featured.bundleIdentifier).font(.title.bold())
                                    Text(featured.availabilityDescription)
                                        .font(.subheadline).foregroundStyle(.white.opacity(0.85))
                                }
                                .foregroundStyle(.white)
                                .frame(width: 290, minHeight: 150, alignment: .leading)
                                .padding(20)
                                .background(LinearGradient(colors: [.indigo, .blue, .teal], startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 24))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal)
                }
            } else {
                ContentUnavailableView("Your storefront starts here", systemImage: "sparkles.rectangle.stack", description: Text("Add a repository to discover apps, updates, and release news."))
                    .padding(.horizontal)
            }
        }
    }

    private func appSection(title: String, apps: [GroupedAppListing]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(title).font(.title2.bold())
                Spacer()
                if !apps.isEmpty { Text("\(apps.count)").font(.caption).foregroundStyle(.secondary) }
            }
            .padding(.horizontal)
            if apps.isEmpty {
                Text("Apps from your repositories will appear here.")
                    .font(.subheadline).foregroundStyle(.secondary).padding(.horizontal)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(apps) { app in
                            Button { selectedApp = app } label: { AppStoreCard(listing: app) }
                                .buttonStyle(.plain)
                        }
                    }.padding(.horizontal)
                }
            }
        }
    }

    private var categorySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Browse Categories").font(.title2.bold()).padding(.horizontal)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    categoryPill("Productivity", symbol: "checklist")
                    categoryPill("Utilities", symbol: "wrench.and.screwdriver")
                    categoryPill("Entertainment", symbol: "play.rectangle")
                    categoryPill("Games", symbol: "gamecontroller")
                }.padding(.horizontal)
            }
        }
    }

    private func categoryPill(_ title: String, symbol: String) -> some View {
        Label(title, systemImage: symbol).font(.subheadline.weight(.medium))
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(.background, in: Capsule())
    }

    @MainActor
    private func refreshSources() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        let parser = SourceFeedParser()
        var failures = 0
        for storedSource in sources {
            let sourceID = storedSource.id
            do {
                let requestURL: URL
                if storedSource.url.host?.lowercased() == "github.com" {
                    requestURL = try parser.githubReleasesURL(for: storedSource.url)
                } else {
                    requestURL = storedSource.url
                }
                var request = URLRequest(url: requestURL)
                request.setValue("application/json", forHTTPHeaderField: "Accept")
                let (data, _) = try await URLSession.shared.data(for: request)
                let feed = try parser.parse(data, sourceURL: storedSource.url, sourceName: storedSource.name)
                for cached in cachedApps where cached.sourceID == sourceID { modelContext.delete(cached) }
                for cached in cachedNews where cached.sourceID == sourceID { modelContext.delete(cached) }
                for app in feed.apps {
                    modelContext.insert(StoredDiscoverApp(id: app.id, name: app.name, bundleIdentifier: app.bundleIdentifier, version: app.version, downloadURL: app.downloadURL, sourceID: sourceID))
                }
                for news in feed.news {
                    modelContext.insert(StoredRepoNews(id: "\(sourceID.uuidString)-\(news.id)", title: news.title, date: news.date, sourceID: sourceID, sourceName: storedSource.name, detail: news.detail))
                }
                try modelContext.save()
            } catch {
                failures += 1
            }
        }
        if failures > 0 { refreshMessage = "\(failures) source(s) could not refresh. Previously cached listings remain available offline." }
    }

    @MainActor
    private func seedCuratedSourcesIfNeeded() {
        guard sources.isEmpty, let url = Bundle.main.url(forResource: "CuratedRepos", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let catalog = try? JSONDecoder().decode(CuratedRepositoryCatalog.self, from: data) else { return }
        for entry in catalog.repos {
            if let url = URL(string: entry.url) {
                modelContext.insert(StoredRepoSource(name: entry.name, url: url, isFavorite: entry.pinned))
            }
        }
    }
}

private struct CuratedRepositoryCatalog: Decodable {
    let repos: [CuratedRepository]
}

private struct CuratedRepository: Decodable {
    let name: String
    let url: String
    let pinned: Bool
}

private struct AppStoreCard: View {
    let listing: GroupedAppListing
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            RoundedRectangle(cornerRadius: 18).fill(LinearGradient(colors: [.purple.opacity(0.7), .blue.opacity(0.8)], startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay { Image(systemName: "app.fill").font(.largeTitle).foregroundStyle(.white) }
                .frame(width: 132, height: 112)
            Text(listing.apps.first?.name ?? listing.bundleIdentifier).font(.headline).lineLimit(1)
            Text(listing.availabilityDescription).font(.caption).foregroundStyle(.secondary)
        }
        .frame(width: 132, alignment: .leading)
    }
}

struct SourceListView: View {
    @Environment(\.modelContext) private var modelContext
    let sources: [StoredRepoSource]
    var onRefresh: () async -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Your Sources").font(.title2.bold())
                Spacer()
                Button("Refresh") { Task { await onRefresh() } }.font(.subheadline)
            }.padding(.horizontal)
            if sources.isEmpty {
                Text("Add a source to populate your storefront.").font(.subheadline).foregroundStyle(.secondary).padding(.horizontal)
            } else {
                ForEach(sources) { source in
                    NavigationLink { SourceDetailView(source: source) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "shippingbox.fill").foregroundStyle(.tint).frame(width: 34, height: 34).background(.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 9))
                            VStack(alignment: .leading) {
                                Text(source.name).font(.headline)
                                Text(source.url.host ?? source.url.absoluteString).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            Button {
                                source.isFavorite.toggle()
                                try? modelContext.save()
                            } label: { Image(systemName: source.isFavorite ? "pin.fill" : "pin") }
                            .buttonStyle(.borderless).accessibilityLabel(source.isFavorite ? "Unpin source" : "Pin source")
                        }
                        .padding(.horizontal).padding(.vertical, 8)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

struct SourceDetailView: View {
    @Query(sort: \StoredDiscoverApp.name) private var apps: [StoredDiscoverApp]
    let source: StoredRepoSource
    var body: some View {
        List(apps.filter { $0.sourceID == source.id }) { app in
            VStack(alignment: .leading) {
                Text(app.name).font(.headline)
                Text("\(app.version) · \(app.bundleIdentifier)").font(.caption).foregroundStyle(.secondary)
            }
        }
        .overlay {
            if apps.filter({ $0.sourceID == source.id }).isEmpty {
                ContentUnavailableView("No cached apps", systemImage: "shippingbox", description: Text("Refresh this source while online to load its catalog."))
            }
        }
        .navigationTitle(source.name)
    }
}

struct AppDetailView: View {
    let listing: GroupedAppListing
    @Bindable var manager: DownloadManager
    @Environment(\.dismiss) private var dismiss
    @Query private var sources: [StoredRepoSource]
    @State private var selectedVersion: AppPackage?

    private var current: AppPackage { selectedVersion ?? listing.apps.first ?? AppPackage(name: listing.bundleIdentifier, bundleIdentifier: listing.bundleIdentifier, version: "Unknown") }

    var body: some View {
        Form {
            Section {
                Label(current.name, systemImage: "app.fill").font(.title2.bold())
                Text(current.bundleIdentifier).font(.caption).foregroundStyle(.secondary)
                Text("Version \(current.version)")
            }
            if listing.apps.count > 1 {
                Section("Available from \(listing.sourceCount) sources") {
                    Picker("Source version", selection: $selectedVersion) {
                        ForEach(listing.apps) { app in
                            Text("\(app.version) · \(sourceLabel(app))").tag(Optional(app))
                        }
                    }
                }
            }
            Section {
                Button {
                    if let url = current.downloadURL { manager.enqueue(name: current.name, from: url) }
                } label: {
                    Label("Download IPA", systemImage: "arrow.down.circle.fill")
                        .frame(maxWidth: .infinity)
                }
                .disabled(current.downloadURL == nil)
            }
        }
        .navigationTitle("App Details")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } } }
        .onAppear { selectedVersion = listing.apps.first }
    }

    private func sourceLabel(_ app: AppPackage) -> String {
        guard let id = app.sourceID, let source = sources.first(where: { $0.id == id }) else {
            return "Repository"
        }
        return source.name
    }
}

struct AddSourceSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var urlText = ""
    @State private var validationError: String?
    let onAdd: (String, URL) -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section("Repository") {
                    TextField("Name", text: $name)
                    TextField("Repository JSON URL or owner/repo URL", text: $urlText)
                        .textInputAutocapitalization(.never).keyboardType(.URL).autocorrectionDisabled()
                }
                if let validationError { Text(validationError).foregroundStyle(.red) }
                Section {
                    Text("AltStore and ESign JSON feeds are supported. GitHub repository URLs load their latest releases.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Add Source")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") { addSource() }.disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || urlText.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func addSource() {
        let value = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        let githubRepository = try? SourceFeedParser().githubReleasesURL(forRepository: value)
        let githubPage = githubRepository.flatMap { _ in URL(string: "https://github.com/\(value)") }
        guard let url = githubPage ?? URL(string: value), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) else {
            validationError = "Enter an HTTP(S) feed URL or a GitHub owner/repository identifier."
            return
        }
        onAdd(name.trimmingCharacters(in: .whitespacesAndNewlines), url)
        dismiss()
    }
}

struct NewsFeedView: View {
    let items: [StoredRepoNews]
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Latest News").font(.title2.bold()).padding(.horizontal)
            if items.isEmpty {
                Text("Release notes from all your sources appear here.").font(.subheadline).foregroundStyle(.secondary).padding(.horizontal)
            } else {
                ForEach(items) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.title).font(.headline)
                        HStack {
                            Text(item.sourceName)
                            if let date = item.date { Text("· \(date, style: .date)") }
                        }.font(.caption).foregroundStyle(.secondary)
                        if let detail = item.detail, !detail.isEmpty { Text(detail).font(.subheadline).lineLimit(3) }
                    }.padding(.horizontal).padding(.vertical, 4)
                }
            }
        }
    }
}

private struct ActiveDownloadsPill: View {
    @Bindable var manager: DownloadManager
    var body: some View {
        HStack(spacing: 8) {
            ProgressView().tint(.white).scaleEffect(0.8)
            Text("\(manager.activeCount) active download\(manager.activeCount == 1 ? "" : "s")")
                .font(.subheadline.weight(.semibold))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16).padding(.vertical, 11)
        .background(.ultraThinMaterial.opacity(0.01), in: Capsule())
        .background(Color.primary.opacity(0.82), in: Capsule())
        .accessibilityElement(children: .combine)
    }
}
