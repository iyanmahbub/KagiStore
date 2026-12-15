// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import Storage
import SwiftUI

/// Entry namespace for the Settings domain.
public enum SettingsFeature {
    /// Destination for the in-app about screen.
    public static let supportURL = AppConfiguration().repositoryURL ?? URL(fileURLWithPath: "/")
    public static let feedbackURL = supportURL.appendingPathComponent("issues")
}

/// Five native Settings groups with a persistent, searchable landing experience.
struct SettingsFeatureView: View {
    let container: AppContainer

    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""
    @State private var logEntries: [String] = []
    @State private var logExportURL: URL?
    @State private var showingLogs = false

    private var hasSearchQuery: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var searchResults: [SettingsSearchEntry] {
        SettingsSearchIndex.search(searchText)
    }

    var body: some View {
        List {
            Section {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    TextField("Search all settings", text: $searchText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.search)
                        .accessibilityIdentifier("settings.searchField")
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear settings search")
                    }
                }
            }

            if !hasSearchQuery {
                SettingsAccountOverviewSection(container: container)
                SettingsUpdateNotice()
                Section {
                    ForEach(SettingsGroup.allCases) { group in
                        NavigationLink {
                            makeDetailView(for: group)
                        } label: {
                            SettingsGroupRow(group: group, breadcrumb: nil)
                                .accessibilityIdentifier("settings.group.\(group.id)")
                        }
                        .accessibilityIdentifier("settings.group.\(group.id)")
                    }
                } header: {
                    Text("Preferences")
                }
            } else if searchResults.isEmpty {
                ContentUnavailableView.search(text: searchText)
            } else {
                Section {
                    ForEach(searchResults) { entry in
                        NavigationLink {
                            makeDetailView(for: entry.group, focusAnchor: entry.anchor)
                        } label: {
                            SettingsSearchResultRow(entry: entry)
                        }
                    }
                } header: {
                    Text("Matching Settings")
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background { AppTheme.canvasBackground.ignoresSafeArea() }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.large)
        .tint(AppTheme.accent)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { dismiss() }
                    .tint(AppTheme.accent)
            }
        }
        .sheet(isPresented: $showingLogs) {
            ActivityLogsView(logger: container.diagnostics, initialEventID: nil) {
                showingLogs = false
            }
        }
        .onChange(of: logEntries) { _, _ in
            removeLogExport()
        }
        .onDisappear {
            removeLogExport()
        }
    }

    private func makeDetailView(for group: SettingsGroup, focusAnchor: String? = nil) -> some View {
        SettingsGroupDetailView(
            group: group,
            container: container,
            logEntries: $logEntries,
            logExportURL: $logExportURL,
            showingLogs: $showingLogs,
            focusAnchor: focusAnchor
        )
    }

    private func removeLogExport() {
        if let logExportURL {
            try? FileManager.default.removeItem(at: logExportURL)
            self.logExportURL = nil
        }
    }
}

/// A compact landing-page row that only appears after the configured feed confirms a newer build.
@MainActor
private struct SettingsUpdateNotice: View {
    @AppStorage("kagistore.update.channel") private var channelRawValue = "stable"
    @State private var updateStatus: SelfUpdateManager.UpdateStatus?

    private var channel: SelfUpdateManager.UpdateChannel {
        SelfUpdateManager.UpdateChannel(rawValue: channelRawValue) ?? .stable
    }

    var body: some View {
        Group {
            if let updateStatus, updateStatus.isUpdateAvailable {
                Section {
                    NavigationLink {
                        List {
                            SelfUpdateSection()
                                .id("about.updates")
                        }
                        .listStyle(.insetGrouped)
                        .navigationTitle("KagiStore Updates")
                        .navigationBarTitleDisplayMode(.inline)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "arrow.down.app.fill")
                                .font(.system(size: 20, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 38, height: 38)
                                .background(
                                    LinearGradient(
                                        colors: [.blue, .cyan],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    ),
                                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                                )
                            VStack(alignment: .leading, spacing: 3) {
                                Text("KagiStore update available")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text("Version \(updateStatus.availableVersion) · Verify checksum")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 4)
                        }
                        .padding(.vertical, 4)
                    }
                    .accessibilityHint("Opens the release details and checksum verification controls.")
                }
            }
        }
        .task(id: channelRawValue) {
            await checkForUpdate()
        }
    }

    private func checkForUpdate() async {
        guard let feedURL = SelfUpdateManager.defaultFeedURL else {
            updateStatus = nil
            return
        }
        let info = Bundle.main.infoDictionary ?? [:]
        let manager = SelfUpdateManager(
            installedVersion: info["CFBundleShortVersionString"] as? String ?? "0",
            installedBuildNumber: info["CFBundleVersion"] as? String ?? "0",
            installedBundleIdentifier: Bundle.main.bundleIdentifier
        )
        guard let releases = try? await manager.fetchReleases(url: feedURL),
              let release = SelfUpdateManager.latestRelease(in: releases, channel: channel),
              let status = try? manager.status(for: release),
              status.isUpdateAvailable else {
            updateStatus = nil
            return
        }
        updateStatus = status
    }
}
