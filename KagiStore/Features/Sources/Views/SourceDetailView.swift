// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import Storage
import SwiftData
import SwiftUI

struct SourceDetailView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \StoredDiscoverApp.name) private var apps: [StoredDiscoverApp]
    @Query(sort: \StoredRepoNews.date, order: .reverse) private var news: [StoredRepoNews]
    @State private var mirrorText = ""
    @State private var githubBundleIdentifier = ""
    @State private var githubAssetPattern = "*.ipa"
    @State private var githubWorkflow = ""
    @State private var githubBranch = ""
    @State private var githubMarketingVersion = ""
    @State private var searchText = ""
    @State private var selectedCategory: String?
    @State private var statusMessage: String?
    let source: StoredRepoSource
    let container: AppContainer
    let onRequestDownloads: ([AppPackage]) -> Void

    private var sourceApps: [StoredDiscoverApp] {
        apps.filter { app in
            app.sourceID == source.id
                && (selectedCategory == nil || app.category == selectedCategory)
                && (searchText.isEmpty
                    || app.name.localizedCaseInsensitiveContains(searchText)
                    || app.bundleIdentifier.localizedCaseInsensitiveContains(searchText))
        }
    }

    private var sourceCategories: [String] {
        Array(Set(apps.filter { $0.sourceID == source.id }.compactMap(\.category))).sorted()
    }

    private var sourceNews: [StoredRepoNews] {
        news.filter { $0.sourceID == source.id }
    }

    private var sourceGroups: [GroupedAppListing] {
        SourceFeedParser().groupAppsByBundleID(sourceApps.map(\.storefrontPackage))
    }

    var body: some View {
        List {
            feedSettingsSection
            githubUpdateSettingsSection
            shareSourceSection

            Section {
                if sourceNews.isEmpty {
                    Text("This source has no cached announcements.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(sourceNews) { item in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.title).font(.headline)
                            if let detail = item.detail, !detail.isEmpty {
                                Text(detail).font(.caption).foregroundStyle(.secondary)
                            }
                            if let url = item.url {
                                Link("Read original", destination: url).font(.caption)
                            }
                        }
                        .padding(.vertical, 3)
                    }
                }
            } header: {
                Text("News · \(sourceNews.count)")
            }

            Section {
                if !sourceCategories.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            categoryPill(nil, title: "All")
                            ForEach(sourceCategories, id: \.self) { category in
                                categoryPill(category, title: category)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
                if sourceApps.isEmpty {
                    ContentUnavailableView(
                        "No cached apps",
                        systemImage: "shippingbox",
                        description: Text("Refresh this source while online to load its catalog.")
                    )
                } else {
                    ForEach(sourceGroups) { listing in
                        NavigationLink {
                            AppDetailView(
                                listing: listing,
                                container: container,
                                manager: container.downloads,
                                relatedListings: sourceGroups,
                                requestDownload: { package in onRequestDownloads([package]) }
                            )
                        } label: {
                            let package = listing.apps.first
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(package?.name ?? listing.bundleIdentifier).font(.headline)
                                    Text("\(package?.version ?? "Unknown") · \(listing.bundleIdentifier)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    if let subtitle = package?.subtitle, !subtitle.isEmpty {
                                        Text(subtitle).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                if package?.downloadURL != nil {
                                    Text("GET")
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(.tint)
                                }
                            }
                        }
                    }
                }
            } header: {
                Text("Apps · \(sourceApps.count)")
            }
        }
        .navigationTitle(source.name)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, prompt: "Search this source")
        .onAppear {
            mirrorText = source.mirrorURL?.absoluteString ?? ""
            githubBundleIdentifier = source.githubBundleIdentifier ?? ""
            githubAssetPattern = source.githubAssetPattern ?? "*.ipa"
            githubWorkflow = source.githubWorkflow ?? ""
            githubBranch = source.githubBranch ?? ""
            githubMarketingVersion = source.githubMarketingVersion ?? ""
        }
        .alert("Source Settings", isPresented: Binding(
            get: { statusMessage != nil },
            set: { if !$0 { statusMessage = nil } }
        )) {
            Button("OK", role: .cancel) { statusMessage = nil }
        } message: {
            Text(statusMessage ?? "")
        }
    }

    private var feedSettingsSection: some View {
        Section {
            LabeledContent("Primary feed", value: source.url.host ?? source.url.absoluteString)
            TextField("Optional backup mirror URL", text: $mirrorText)
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
                .autocorrectionDisabled()
            if source.isUsingMirror == true {
                Label("Using Mirror", systemImage: "arrow.triangle.2.circlepath")
                    .foregroundStyle(.orange)
            }
            Button("Save Mirror") { saveMirror() }
            Toggle("Show in Discover", isOn: Binding(
                get: { source.isHiddenFromDiscover != true },
                set: { source.isHiddenFromDiscover = !$0; savePreferences() }
            ))
            Toggle("Automatic app updates", isOn: Binding(
                get: { source.autoUpdateEnabled != false },
                set: { source.autoUpdateEnabled = $0; savePreferences() }
            ))
        } header: {
            Text("Feed Settings")
        }

    }

    @ViewBuilder
    private var githubUpdateSettingsSection: some View {
        if source.url.host?.lowercased() == "github.com" {
            Section {
                TextField("Installed app bundle identifier", text: $githubBundleIdentifier)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("Release asset / artifact pattern", text: $githubAssetPattern)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Text("Use wildcards such as Reader-*.ipa to match versioned releases.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("Actions workflow (optional)", text: $githubWorkflow)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if !githubWorkflow.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    TextField("Actions branch", text: $githubBranch)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("Installed marketing version", text: $githubMarketingVersion)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Text("Only successful artifacts for the selected workflow and branch are considered.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Button("Save GitHub update settings", action: saveGitHubSettings)
            } header: {
                Text("GitHub Update Discovery")
            }
            .id("source.github-updates")
        }
    }

    private var shareSourceSection: some View {
        Section {
            TransferQRCodeView(url: source.url)
            ShareLink(item: source.url) {
                Label("Share repository link", systemImage: "square.and.arrow.up")
            }
        } header: {
            Text("Share Source")
        }
    }

    private func categoryPill(_ category: String?, title: String) -> some View {
        Button {
            selectedCategory = category
        } label: {
            Text(title)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(
                    selectedCategory == category ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.1),
                    in: Capsule()
                )
        }
        .buttonStyle(.plain)
    }

    private func savePreferences() {
        do {
            try modelContext.save()
        } catch {
            statusMessage = "Preferences could not be saved: \(error.localizedDescription)"
        }
    }

    private func saveGitHubSettings() {
        let bundle = githubBundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        let pattern = githubAssetPattern.trimmingCharacters(in: .whitespacesAndNewlines)
        let workflow = githubWorkflow.trimmingCharacters(in: .whitespacesAndNewlines)
        let branch = githubBranch.trimmingCharacters(in: .whitespacesAndNewlines)
        let marketingVersion = githubMarketingVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard bundle.isEmpty || bundle.contains(".") else {
            statusMessage = "Enter the app's reverse-DNS bundle identifier."
            return
        }
        guard workflow.isEmpty || !branch.isEmpty else {
            statusMessage = "Choose the branch to filter Actions artifacts."
            return
        }
        source.githubBundleIdentifier = bundle.isEmpty ? nil : bundle
        source.githubAssetPattern = pattern.isEmpty ? "*.ipa" : pattern
        source.githubWorkflow = workflow.isEmpty ? nil : workflow
        source.githubBranch = workflow.isEmpty ? nil : branch
        source.githubMarketingVersion = workflow.isEmpty || marketingVersion.isEmpty ? nil : marketingVersion
        do {
            try modelContext.save()
            statusMessage = "GitHub update discovery settings saved."
        } catch {
            statusMessage = "GitHub update settings could not be saved: \(error.localizedDescription)"
        }
    }

    private func saveMirror() {
        let value = mirrorText.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty {
            source.mirrorURL = nil
        } else {
            guard let mirror = try? SourceFeedParser().normalizeSourceURL(value),
                  mirror != source.url else {
                statusMessage = "Enter a valid mirror URL different from the primary feed."
                return
            }
            source.mirrorURL = mirror
        }
        source.isUsingMirror = false
        do {
            try modelContext.save()
            statusMessage = "Backup mirror settings saved."
        } catch {
            statusMessage = "Settings could not be saved: \(error.localizedDescription)"
        }
    }
}
