// Copyright (c) KagiStore. All rights reserved.

import Foundation
import SwiftUI

struct SettingsAdvancedSettingsView: View {
    let page: SettingsAdvancedPage
    let container: AppContainer?

    @State private var logEntries: [String] = []
    @State private var logExportURL: URL?
    @State private var showingLogs = false

    var body: some View {
        List {
            switch page {
            case .appleAccount:
                if let container { AnisetteServerSettingsSection(container: container) }
                SigningAccountPreferencesSection()
            case .trust:
                if let container { AdvancedTrustControls(container: container) }
            case .bundle:
                CoreEngineSettingsSection()
                if let container { AdvancedBundleControls(container: container) }
            case .tweaks:
                if let container {
                    Section {
                        LabeledContent("Supported packages", value: ".deb · .dylib · .framework · .bundle · .appex")
                        LabeledContent("Tweak Vault", value: container.tweakVaultDirectory.lastPathComponent)
                        NavigationLink { GamesView(container: container) } label: { Label("JIT Scripts & Pairing", systemImage: "bolt.fill") }
                        NavigationLink { VirtualContainerListView(container: container) } label: { Label("Guest Container Profiles", systemImage: "shippingbox") }
                    } header: { Text("Tweak Vault & Injection Path") }
                }
            case .catalog:
                if let container {
                    AdvancedCatalogControls(container: container)
                }
            case .pairing:
                if let container {
                    AdvancedPairingControls(container: container)
                }
            case .transfer:
                if let container {
                    Section {
                        NavigationLink { FilesView(container: container) } label: { Label("Open Files Transfer Controls", systemImage: "wifi.router") }
                    } header: { Text("Transfer Directory & Snapshots") }
                    ConnectivitySettingsSection(container: container)
                }
            case .studio:
                if let container {
                    AdvancedStudioControls(container: container)
                }
            case .appearance:
                AppearanceSettingsSection()
            case .navigation:
                if let container {
                    NavigationPreferencesSection(router: container.tabs)
                    NotificationPreferencesSection(container: container)
                }
            case .privacy:
                if let container {
                    SecuritySettingsSection(container: container)
                    PrivacyPreferencesSection()
                    NotificationPreferencesSection(container: container)
                    DiagnosticsPreferencesSection(container: container)
                }
            case .backup:
                if let container {
                    StorageSettingsSection(container: container)
                    VaultBackupSection(container: container)
                }
            case .updates:
                if let container {
                    AdvancedUpdateControls(container: container)
                    DiagnosticsPreferencesSection(container: container)
                    DiagnosticsSettingsSection(
                        container: container,
                        logEntries: $logEntries,
                        logExportURL: $logExportURL,
                        showingLogs: $showingLogs
                    )
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background { AppTheme.canvasBackground.ignoresSafeArea() }
        .navigationTitle(page.title)
        .navigationBarTitleDisplayMode(.inline)
        .tint(AppTheme.accent)
        .sheet(isPresented: $showingLogs) {
            if let container {
                ActivityLogsView(logger: container.diagnostics, initialEventID: nil) { showingLogs = false }
            }
        }
        .onChange(of: logEntries) { _, _ in removeLogExport() }
        .onDisappear(perform: removeLogExport)
    }

    private func removeLogExport() {
        if let logExportURL {
            try? FileManager.default.removeItem(at: logExportURL)
            self.logExportURL = nil
        }
    }
}

enum SettingsAdvancedPage {
    case appleAccount, trust, bundle, tweaks, catalog, pairing, transfer, studio
    case appearance, navigation, privacy, backup, updates

    var title: String {
        switch self {
        case .appleAccount: "Apple Account Advanced"
        case .trust: "Advanced Trust"
        case .bundle: "Advanced Bundle Rules"
        case .tweaks: "Tweak Vault & Injection"
        case .catalog: "Advanced Catalog & Ingest"
        case .pairing: "Advanced Pairing & Queue"
        case .transfer: "Local Transfer"
        case .studio: "Studio & Automation"
        case .appearance: "Appearance"
        case .navigation: "Navigation & Language"
        case .privacy: "Privacy & Notifications"
        case .backup: "Backup & Storage"
        case .updates: "Updates & Diagnostics"
        }
    }
}

struct SettingsPreferenceResetButton: View {
    let container: AppContainer
    @State private var showingFirstConfirmation = false
    @State private var showingFinalConfirmation = false

    var body: some View {
        Button(role: .destructive) { showingFirstConfirmation = true } label: {
            HStack {
                Image(systemName: "arrow.counterclockwise")
                Text("Reset All Settings")
                Spacer()
            }
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 14)
            .padding(.vertical, 14)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).strokeBorder(Color.red.opacity(0.45), lineWidth: 1))
        }
        .confirmationDialog("Reset all settings?", isPresented: $showingFirstConfirmation, titleVisibility: .visible) {
            Button("Continue to Final Confirmation", role: .destructive) { showingFinalConfirmation = true }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Preferences return to defaults. Accounts, certificates, passwords, pairing files, Library data, and backups remain untouched.")
        }
        .alert("Final Settings Reset", isPresented: $showingFinalConfirmation) {
            Button("Reset All Settings", role: .destructive) { SettingsPreferenceReset.apply(container: container) }
            Button("Keep Settings", role: .cancel) {}
        } message: {
            Text("This cannot be undone. Signing secrets and local files are not deleted.")
        }
        .accessibilityHint("Requires two confirmations. It does not remove identity credentials or user files.")
    }
}

struct AboutScreen: View {
    let container: AppContainer
    var showAcknowledgmentsOnOpen = false

    @State private var showingAcknowledgments = false

    private var branchName: String {
        let info = Bundle.main.infoDictionary ?? [:]
        return (info["GitBranch"] as? String)
            ?? (info["SourceBranch"] as? String)
            ?? "Not embedded in this build"
    }

    var body: some View {
        List {
            Section {
                LabeledContent("Name", value: container.configuration.displayName)
                LabeledContent("Version", value: container.configuration.version)
                LabeledContent("Build", value: container.configuration.buildNumber)
                LabeledContent("Branch", value: branchName)
            } header: {
                Text("KagiStore")
            }

            Section {
                LabeledContent("Signing Engines", value: "Core • Native • Standard (Standalone)")
                LabeledContent("iOS Compatibility", value: "iOS 17.0 – 27+")
            } header: { Text("Compatibility & Engines") }

            Section {
                Button("Open-Source Acknowledgments") { showingAcknowledgments = true }
                if let repositoryURL = container.configuration.repositoryURL {
                    Link("Source repository", destination: repositoryURL)
                    Link("Feedback & issue reports", destination: repositoryURL.appendingPathComponent("issues"))
                }
            } header: { Text("Open-Source Acknowledgments") }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background { AppTheme.canvasBackground.ignoresSafeArea() }
        .navigationTitle("About KagiStore")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showingAcknowledgments) { OpenSourceLegalNoticesView() }
        .task {
            if showAcknowledgmentsOnOpen { showingAcknowledgments = true }
        }
    }
}
