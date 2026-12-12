// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import Storage
import SwiftUI

/// Entry namespace for the Settings domain.
public enum SettingsFeature {
    /// Destination for the in-app about screen.
    public static let supportURL = URL(string: "https://github.com/iyanmahbub/KagiStore")
        ?? URL(fileURLWithPath: "/")
    public static let feedbackURL = URL(string: "https://github.com/iyanmahbub/KagiStore/issues")
        ?? supportURL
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
            if !hasSearchQuery {
                SettingsAccountOverviewSection(container: container)
                SettingsUpdateNotice()
                Section("Preferences") {
                    ForEach(SettingsGroup.allCases) { group in
                        NavigationLink {
                            makeDetailView(for: group)
                        } label: {
                            SettingsGroupRow(group: group, breadcrumb: nil)
                                .accessibilityIdentifier("settings.group.\(group.id)")
                        }
                        .accessibilityIdentifier("settings.group.\(group.id)")
                    }
                }
            } else if searchResults.isEmpty {
                ContentUnavailableView.search(text: searchText)
            } else {
                Section("Matching Settings") {
                    ForEach(searchResults) { entry in
                        NavigationLink {
                            makeDetailView(for: entry.group, focusAnchor: entry.anchor)
                        } label: {
                            SettingsSearchResultRow(entry: entry)
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.large)
        .tint(AppTheme.accent)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            SettingsSearchDock(text: $searchText)
        }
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
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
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
