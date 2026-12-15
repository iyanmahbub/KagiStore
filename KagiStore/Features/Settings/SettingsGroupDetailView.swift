// Copyright (c) KagiStore. All rights reserved.

import Foundation
import SwiftUI

/// Focused controls for one of the five Settings groups.
struct SettingsGroupDetailView: View {
    let group: SettingsGroup
    let container: AppContainer
    @Binding var logEntries: [String]
    @Binding var logExportURL: URL?
    @Binding var showingLogs: Bool
    private let focusAnchor: String?

    @State private var searchText = ""
    @State private var developerTapCount = 0
    @State private var showingDeveloperConsole = false
    @State private var showingOnboarding = false

    init(
        group: SettingsGroup,
        container: AppContainer,
        logEntries: Binding<[String]>,
        logExportURL: Binding<URL?>,
        showingLogs: Binding<Bool>,
        focusAnchor: String? = nil
    ) {
        self.group = group
        self.container = container
        _logEntries = logEntries
        _logExportURL = logExportURL
        _showingLogs = showingLogs
        self.focusAnchor = focusAnchor
    }

    private var hasSearchQuery: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var matchingEntries: [SettingsSearchEntry] {
        SettingsSearchIndex.search(searchText, group: group)
    }

    var body: some View {
        ScrollViewReader { proxy in
            List {
                if hasSearchQuery {
                    if matchingEntries.isEmpty {
                        Section {
                            ContentUnavailableView.search(text: searchText)
                        } header: {
                            Text("Search")
                        }
                    } else {
                        Section {
                            ForEach(matchingEntries) { entry in
                                Button {
                                    withAnimation(.easeInOut(duration: 0.25)) {
                                        proxy.scrollTo(entry.anchor, anchor: .top)
                                    }
                                } label: {
                                    SettingsSearchResultRow(entry: entry)
                                }
                                .buttonStyle(.plain)
                            }
                        } header: {
                            Text("Matching Settings")
                        }
                    }
                }
                groupSections
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background { AppTheme.canvasBackground.ignoresSafeArea() }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(group.title)
            .navigationBarTitleDisplayMode(.inline)
            .tint(AppTheme.accent)
            .searchable(text: $searchText, prompt: "Search \(group.title)")
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .task(id: focusAnchor) {
                guard let focusAnchor else { return }
                await Task.yield()
                withAnimation(.easeInOut(duration: 0.25)) {
                    proxy.scrollTo(focusAnchor, anchor: .top)
                }
            }
        }
        .sheet(isPresented: $showingOnboarding) {
            HomeOnboardingSheet(container: container)
        }
        #if DEBUG || STAGING
        .sheet(isPresented: $showingDeveloperConsole) {
            DebugMenuView(logger: container.logger)
        }
        #endif
    }

    @ViewBuilder
    private var groupSections: some View {
        switch group {
        case .coreConnectivity:
            CoreEngineSettingsSection()
            AnisetteServerSettingsSection(container: container)
            SigningAccountPreferencesSection()
            GitHubTokenSettingsSection(container: container)
            SigningSettingsSection()
            Section {
                NavigationLink {
                    CertificatesView(container: container)
                } label: {
                    Label("Manage Certificates & Apple IDs", systemImage: "person.badge.key")
                }
            } header: {
                Text("Signing Identities")
            }
            ConnectivitySettingsSection(container: container)
            LoopbackTunnelSettingsSection(container: container)
            Section {
                NavigationLink {
                    ConnectionDiagnosticsView(container: container)
                        .id(ConnectionDiagnosticsView.routeIdentifier)
                } label: {
                    Label("Fix My Connection", systemImage: "stethoscope")
                }
            } header: {
                Text("Connection Diagnostics")
            }
            InstallationSettingsSection(container: container)

        case .generalAppearance:
            AppearanceSettingsSection()
            NavigationPreferencesSection(router: container.tabs)
            GeneralPreferencesSection(container: container)
            MoreToolsSettingsSection(container: container)
            Section {
                NavigationLink {
                    ShortcutsCatalogView()
                } label: {
                    Label("Siri & Shortcuts Guide", systemImage: "sparkles")
                }
                LabeledContent(
                    "Keyboard Shortcuts",
                    value: "⌘1–\(container.tabs.visibleTabs.count) · ⌘F · ⌘R · ⌘I · ⌘,"
                )
                Button("Replay onboarding walkthrough") { showingOnboarding = true }
                #if DEBUG || STAGING
                Button {
                    developerTapCount += 1
                    if developerTapCount >= 7 {
                        developerTapCount = 0
                        showingDeveloperConsole = true
                    }
                } label: {
                    Label("Developer Console · tap 7 times", systemImage: "terminal")
                }
                .accessibilityHint("Tap seven times to open the developer console.")
                #endif
            } header: {
                Text("Shortcuts & Walkthrough")
            }
            .id("general.shortcuts")

        case .notificationsAutomation:
            AutomationSettingsSection(container: container)
            SigningAutomationSettingsSection()
            AutomationPreferenceSettingsSection(container: container)
            NotificationPreferencesSection(container: container)

        case .privacySecurity:
            PrivacyPreferencesSection()
            SecuritySettingsSection(container: container)

        case .storageBackupsAbout:
            StorageSettingsSection(container: container)
            VaultBackupSection(container: container)
            DiagnosticsPreferencesSection(container: container)
            DiagnosticsSettingsSection(
                container: container,
                logEntries: $logEntries,
                logExportURL: $logExportURL,
                showingLogs: $showingLogs
            )
            SelfUpdateSection()
                .id("about.updates")
            AboutSettingsSection(container: container)
        }
    }
}
