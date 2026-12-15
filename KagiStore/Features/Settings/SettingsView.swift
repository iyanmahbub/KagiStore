// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import Signing
import Storage
import SwiftData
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
    @State private var updateAvailableVersion: String?
    @State private var anisetteCooldownRemaining: TimeInterval = 0
    @Query(sort: \StoredAppleIDAccount.updatedAt, order: .reverse)
    private var accounts: [StoredAppleIDAccount]
    @Query(sort: \StoredCertificate.importedAt, order: .reverse)
    private var certificates: [StoredCertificate]
    @AppStorage("defaultSigningTeamID") private var preferredTeamID = ""
    @AppStorage("defaultAppleIDAccountID") private var preferredAccountID = ""
    @AppStorage("defaultCertificateID") private var preferredCertificateID = ""

    private var hasSearchQuery: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var searchResults: [SettingsSearchEntry] {
        SettingsSearchIndex.search(searchText)
    }

    private var preferredAccount: StoredAppleIDAccount? {
        return accounts.first(where: { $0.id.uuidString == preferredAccountID })
            ?? accounts.first(where: {
                !preferredTeamID.isEmpty
                    && $0.teamIdentifier.caseInsensitiveCompare(preferredTeamID) == .orderedSame
            })
            ?? accounts.first
    }

    private var preferredCertificate: StoredCertificate? {
        if let selectedID = UUID(uuidString: preferredCertificateID),
           let selected = certificates.first(where: { $0.id == selectedID }) {
            return selected
        }
        return certificates.first(where: {
            !preferredTeamID.isEmpty
                && $0.teamIdentifier?.caseInsensitiveCompare(preferredTeamID) == .orderedSame
        }) ?? certificates.first
    }

    private var identityHealth: (title: String, symbol: String, tint: Color) {
        if anisetteCooldownRemaining > 0 {
            return ("Apple ID server cooling down", "clock.badge.exclamationmark", .orange)
        }
        if let certificate = preferredCertificate {
            if (certificate.expirationDate ?? .distantFuture) <= .now {
                return ("Certificate expired", "exclamationmark.circle.fill", .red)
            }
            switch certificate.revocationStatus {
            case .revoked:
                return ("Certificate revoked", "exclamationmark.circle.fill", .red)
            case .unknown, .checkFailed:
                return ("Certificate health check needed", "questionmark.circle.fill", .orange)
            case .valid:
                return ("Signing identity healthy", "checkmark.circle.fill", .green)
            }
        }
        if let preferredAccount {
            return preferredAccount.expirationDate > .now
                ? ("Apple ID session active", "checkmark.circle.fill", .green)
                : ("Apple ID session expired", "exclamationmark.circle.fill", .red)
        }
        return ("No signing identity configured", "person.crop.circle.badge.exclamationmark", .secondary)
    }

    var body: some View {
        List {
            if !hasSearchQuery {
                SettingsAccountOverviewSection(container: container)
            }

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
                .listRowBackground(Color(uiColor: .secondarySystemBackground))
            }

            if !hasSearchQuery {
                SettingsUpdateNotice(availableVersion: $updateAvailableVersion)

                Section {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(identityHealth.title)
                                .font(.subheadline.weight(.semibold))
                            if !preferredTeamID.isEmpty {
                                Text("Preferred team · \(preferredTeamID)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } icon: {
                        Image(systemName: identityHealth.symbol)
                            .foregroundStyle(identityHealth.tint)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("settings.identityHealth")
                }
                .listRowBackground(Color(uiColor: .secondarySystemBackground))

                Section {
                    ForEach(SettingsGroup.allCases) { group in
                        NavigationLink {
                            makeDetailView(for: group)
                        } label: {
                            SettingsDashboardRow(
                                group.title,
                                systemImage: group.symbol,
                                tint: group.iconColors.first ?? AppTheme.accent
                            ) {
                                groupAccessory(for: group)
                            }
                        }
                        .accessibilityIdentifier("settings.group.\(group.id)")
                    }
                } header: {
                    Text("Preferences")
                }
                .listRowBackground(Color(uiColor: .secondarySystemBackground))
            } else if searchResults.isEmpty {
                ContentUnavailableView.search(text: searchText)
                    .listRowBackground(Color.clear)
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
                .listRowBackground(Color(uiColor: .secondarySystemBackground))
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Color.black.ignoresSafeArea())
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.large)
        .tint(AppTheme.accent)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { dismiss() }
                    .tint(AppTheme.accent)
                    .accessibilityIdentifier("settings.done")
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
        .task(id: preferredAccount?.anisetteServerURL.absoluteString) {
            await refreshAnisetteCooldownPeriodically()
        }
    }

    @MainActor
    private func refreshAnisetteCooldownPeriodically() async {
        while !Task.isCancelled {
            if let serverURL = preferredAccount?.anisetteServerURL {
                anisetteCooldownRemaining = await AnisetteServerCircuitBreaker.shared
                    .cooldownRemaining(for: serverURL)
            } else {
                anisetteCooldownRemaining = 0
            }
            try? await Task.sleep(for: .seconds(15))
        }
    }

    @ViewBuilder
    private func groupAccessory(for group: SettingsGroup) -> some View {
        if group == .signingProtection, preferredAccount == nil, preferredCertificate == nil {
            SettingsStatusBadge(text: "!", tint: .orange)
                .accessibilityLabel("Signing identity needs setup")
        } else if group == .connectivityServer, let account = preferredAccount,
                  account.expirationDate <= .now {
            SettingsStatusBadge(text: "!", tint: .red)
                .accessibilityLabel("Apple ID session expired")
        } else if group == .general, updateAvailableVersion != nil {
            SettingsStatusBadge(text: "1")
        } else {
            EmptyView()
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
    @Binding var availableVersion: String?
    @AppStorage("kagistore.update.channel") private var channelRawValue = "stable"

    private var channel: SelfUpdateManager.UpdateChannel {
        SelfUpdateManager.UpdateChannel(rawValue: channelRawValue) ?? .stable
    }

    var body: some View {
        Group {
            if let availableVersion {
                Section {
                    NavigationLink {
                        List {
                            SelfUpdateSection()
                                .id("about.updates")
                        }
                        .listStyle(.insetGrouped)
                        .scrollContentBackground(.hidden)
                        .background(Color.black.ignoresSafeArea())
                        .navigationTitle("KagiStore Updates")
                        .navigationBarTitleDisplayMode(.inline)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "arrow.down.app.fill")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 34, height: 34)
                                .background(AppTheme.crystalGradient, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                            VStack(alignment: .leading, spacing: 2) {
                                Text("KagiStore update available")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text("Version \(availableVersion) · Verify checksum")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 4)
                            SettingsStatusBadge(text: "1")
                        }
                        .padding(.vertical, 3)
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
            availableVersion = nil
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
            availableVersion = nil
            return
        }
        availableVersion = status.availableVersion
    }
}
