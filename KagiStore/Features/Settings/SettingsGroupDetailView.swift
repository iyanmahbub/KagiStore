// Copyright (c) KagiStore. All rights reserved.

import Foundation
import SwiftUI

/// Focused controls for one of the Settings groups.
struct SettingsGroupDetailView: View {
    let group: SettingsGroup
    let container: AppContainer
    @Binding var logEntries: [String]
    @Binding var logExportURL: URL?
    @Binding var showingLogs: Bool

    @State private var developerTapCount = 0
    @State private var showingDeveloperConsole = false
    @State private var showingOnboarding = false

    var body: some View {
        List {
            switch group {
            case .engines:
                CoreEngineSettingsSection()
            case .signing:
                SigningAccountPreferencesSection()
                SigningSettingsSection()
                Section {
                    NavigationLink {
                        CertificatesView(container: container)
                    } label: {
                        Label("Manage Certificates & Apple IDs", systemImage: "person.badge.key")
                    }
                }
            case .network:
                ConnectivitySettingsSection(container: container)
            case .installation:
                InstallationSettingsSection(container: container)
            case .automation:
                AutomationSettingsSection(container: container)
                AutomationPreferenceSettingsSection(container: container)
                SelfUpdateSection()
            case .appearance:
                AppearanceSettingsSection()
                NavigationPreferencesSection(router: container.tabs)
            case .privacy:
                PrivacyPreferencesSection()
                SecuritySettingsSection(container: container)
                VaultBackupSection(container: container)
            case .diagnostics:
                DiagnosticsPreferencesSection(container: container)
                DiagnosticsSettingsSection(
                    container: container,
                    logEntries: $logEntries,
                    logExportURL: $logExportURL,
                    showingLogs: $showingLogs
                )
                Section("Shortcuts & About") {
                    NavigationLink {
                        ShortcutsCatalogView()
                    } label: {
                        Label("Siri & Shortcuts Guide", systemImage: "sparkles")
                    }
                    LabeledContent("Keyboard Shortcuts", value: "⌘1–5 · ⌘F · ⌘R · ⌘I · ⌘,")
                    Button("Replay onboarding walkthrough") { showingOnboarding = true }
                    #if DEBUG || STAGING
                    Button {
                        developerTapCount += 1
                        if developerTapCount >= 7 {
                            developerTapCount = 0
                            showingDeveloperConsole = true
                        }
                    } label: {
                        Label("Developer Mode · tap 7 times", systemImage: "terminal")
                    }
                    .accessibilityHint("Tap seven times to open the developer console.")
                    #endif
                    Text("KagiStore is free software licensed under GPL-3.0.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                MoreToolsSettingsSection(container: container)
                AboutSettingsSection(container: container)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(group.title)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showingOnboarding) {
            HomeOnboardingSheet(container: container)
        }
        #if DEBUG || STAGING
        .sheet(isPresented: $showingDeveloperConsole) {
            DebugMenuView(logger: container.logger)
        }
        #endif
    }
}
