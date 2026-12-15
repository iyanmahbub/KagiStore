// Copyright (c) KagiStore. All rights reserved.

import Foundation
import SwiftUI

private enum SettingsDetailSheet: String, Identifiable {
    case onboarding
    #if DEBUG || STAGING
    case developerConsole
    #endif

    var id: String { rawValue }
}

struct SettingsGroupDetailView: View {
    let group: SettingsGroup
    let container: AppContainer
    @Binding var logEntries: [String]
    @Binding var logExportURL: URL?
    @Binding var showingLogs: Bool
    private let focusAnchor: String?

    @State private var searchText = ""
    @State private var developerTapCount = 0
    @State private var activeSheet: SettingsDetailSheet?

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
            .background(Color.black.ignoresSafeArea())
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
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .onboarding:
                HomeOnboardingSheet(container: container)
            #if DEBUG || STAGING
            case .developerConsole:
                DebugMenuView(logger: container.logger)
            #endif
            }
        }
    }

    @ViewBuilder
    private var groupSections: some View {
        switch group {
        case .general:
            AboutSettingsSection(container: container)
            SelfUpdateSection()
                .id("about.updates")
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
                Button("Replay onboarding walkthrough") { activeSheet = .onboarding }
                #if DEBUG || STAGING
                Button {
                    developerTapCount += 1
                    if developerTapCount >= 7 {
                        developerTapCount = 0
                        activeSheet = .developerConsole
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

        case .signingProtection:
            CoreEngineSettingsSection()
            SigningAccountPreferencesSection()
            SigningSettingsSection()
            SigningAutomationSettingsSection()
            AutomationSettingsSection(container: container)
            GitHubTokenSettingsSection(container: container)
            Section {
                NavigationLink {
                    CertificatesView(container: container)
                } label: {
                    Label("Manage Certificates & Apple IDs", systemImage: "person.badge.key")
                }
            } header: {
                Text("Signing Identities")
            }

        case .connectivityServer:
            AnisetteServerSettingsSection(container: container)
            ConnectivitySettingsSection(container: container)
            LoopbackTunnelSettingsSection(container: container)
            InstallationSettingsSection(container: container)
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

        case .sourcesNetworkAutomation:
            AutomationPreferenceSettingsSection(container: container)
            NotificationPreferencesSection(container: container)
            Section {
                NavigationLink {
                    SourcesRootView(container: container)
                } label: {
                    Label("Sources & News", systemImage: "antenna.radiowaves.left.and.right")
                }
                NavigationLink {
                    DownloadsView(container: container)
                } label: {
                    Label("Downloaded IPAs & Queue", systemImage: "arrow.down.circle")
                }
                NavigationLink {
                    FilesView(container: container)
                } label: {
                    Label("Browser Bootstrap & WebDAV Portal", systemImage: "wifi.router")
                }
                NavigationLink {
                    GamesView(container: container)
                } label: {
                    Label("Pairing, JIT & Guest Workflows", systemImage: "point.3.connected.trianglepath.dotted")
                }
            } header: {
                Text("Sources & Network Tools")
            }

        case .appearancePrivacyStorage:
            AppearanceSettingsSection()
            NavigationPreferencesSection(router: container.tabs)
            PrivacyPreferencesSection()
            SecuritySettingsSection(container: container)
            StorageSettingsSection(container: container)
            VaultBackupSection(container: container)
            DiagnosticsPreferencesSection(container: container)
            DiagnosticsSettingsSection(
                container: container,
                logEntries: $logEntries,
                logExportURL: $logExportURL,
                showingLogs: $showingLogs
            )
            Section {
                NavigationLink {
                    AboutSettingsSection(container: container)
                } label: {
                    Label("Reset All Settings", systemImage: "arrow.counterclockwise")
                }
            }
        }
    }
}
