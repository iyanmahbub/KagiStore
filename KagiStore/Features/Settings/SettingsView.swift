// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import Signing
import Storage
import SwiftData
import SwiftUI

/// Native inset-grouped settings dashboard with direct searchable section jumps.
struct SettingsFeatureView: View {
    let container: AppContainer

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var searchText = ""
    @State private var highlightedSection: String?
    @State private var anisetteCooldownRemaining: TimeInterval = 0
    @State private var logEntries: [String] = []
    @State private var showingLogs = false

    @Query(sort: \StoredAppleIDAccount.updatedAt, order: .reverse)
    private var accounts: [StoredAppleIDAccount]
    @Query(sort: \StoredCertificate.importedAt, order: .reverse)
    private var certificates: [StoredCertificate]
    @AppStorage("defaultSigningTeamID") private var preferredTeamID = ""
    @AppStorage("defaultAppleIDAccountID") private var preferredAccountID = ""
    @AppStorage("defaultCertificateID") private var preferredCertificateID = ""

    private var preferredAccount: StoredAppleIDAccount? {
        accounts.first(where: { $0.id.uuidString == preferredAccountID })
            ?? accounts.first(where: {
                !preferredTeamID.isEmpty && $0.teamIdentifier.caseInsensitiveCompare(preferredTeamID) == .orderedSame
            })
            ?? accounts.first
    }

    private var preferredCertificate: StoredCertificate? {
        if let id = UUID(uuidString: preferredCertificateID), let selected = certificates.first(where: { $0.id == id }) {
            return selected
        }
        return certificates.first(where: {
            !preferredTeamID.isEmpty && $0.teamIdentifier?.caseInsensitiveCompare(preferredTeamID) == .orderedSame
        }) ?? certificates.first
    }

    private var searchResults: [SettingsSearchEntry] { SettingsSearchIndex.search(searchText) }

    private var anisetteHost: String? {
        preferredAccount?.anisetteServerURL.host ?? container.configuration.anisetteServerURL?.host
    }

    var body: some View {
        ScrollViewReader { proxy in
            List {
                SettingsWorkflowHeader(
                    account: preferredAccount,
                    certificate: preferredCertificate,
                    configuredAnisetteHost: anisetteHost,
                    searchText: $searchText,
                    results: searchResults,
                    highlightedSection: $highlightedSection,
                    onOpenSearchResult: { entry in jump(to: entry, using: proxy) },
                    cooldown: anisetteCooldownRemaining,
                    onSwitchServer: { jumpToSection("settings.account", using: proxy) }
                )
                SettingsAppleAccountWorkflowSection(container: container, account: preferredAccount, highlightedSection: $highlightedSection)
                SettingsTrustWorkflowSection(container: container, certificate: preferredCertificate, highlightedSection: $highlightedSection)
                SettingsSigningBundleWorkflowSection(container: container, highlightedSection: $highlightedSection)
                SettingsTweakWorkflowSection(container: container, highlightedSection: $highlightedSection)
                SettingsSourcesWorkflowSection(container: container, highlightedSection: $highlightedSection)
                SettingsPairingWorkflowSection(container: container, highlightedSection: $highlightedSection)
                SettingsLocalTransferWorkflowSection(container: container, highlightedSection: $highlightedSection)
                SettingsToolsStudioWorkflowSection(container: container, highlightedSection: $highlightedSection)
                SettingsAppearanceWorkflowSection(highlightedSection: $highlightedSection)
                SettingsNavigationWorkflowSection(container: container, highlightedSection: $highlightedSection)
                SettingsPrivacyWorkflowSection(container: container, highlightedSection: $highlightedSection)
                SettingsBackupStorageWorkflowSection(container: container, highlightedSection: $highlightedSection)
                SettingsUpdatesDiagnosticsWorkflowSection(
                    container: container,
                    highlightedSection: $highlightedSection,
                    logEntries: $logEntries,
                    showingLogs: $showingLogs
                )
                SettingsAboutAndResetWorkflowSection(container: container)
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
                        .accessibilityIdentifier("settings.done")
                }
            }
            .sheet(isPresented: $showingLogs) {
                ActivityLogsView(logger: container.diagnostics, initialEventID: nil) { showingLogs = false }
            }
            .task(id: preferredAccount?.anisetteServerURL.absoluteString) {
                await refreshAnisetteCooldownPeriodically()
            }
        }
    }

    @MainActor
    private func refreshAnisetteCooldownPeriodically() async {
        while !Task.isCancelled {
            if let serverURL = preferredAccount?.anisetteServerURL {
                anisetteCooldownRemaining = await AnisetteServerCircuitBreaker.shared.cooldownRemaining(for: serverURL)
            } else {
                anisetteCooldownRemaining = 0
            }
            try? await Task.sleep(for: .seconds(15))
        }
    }

    private func jump(to entry: SettingsSearchEntry, using proxy: ScrollViewProxy) {
        let target = sectionID(for: entry)
        jumpToSection(target, using: proxy)
    }

    private func sectionID(for entry: SettingsSearchEntry) -> String {
        let anchor = entry.anchor.lowercased()
        if anchor.contains("identity") || anchor.contains("anisette") { return "settings.account" }
        if anchor.contains("revocation") || anchor.contains("certificate") || anchor.contains("signing-policies") { return "settings.trust" }
        if anchor.contains("engine") || anchor.contains("bundle") || anchor.contains("entitlement") { return "settings.signing" }
        if anchor.contains("tweak") || anchor.contains("jit") || anchor.contains("container") { return "settings.tweaks" }
        if anchor.contains("source") || anchor.contains("download") || anchor.contains("clipboard") { return "settings.sources" }
        if anchor.contains("pairing") || anchor.contains("installation") || anchor.contains("connectivity") { return "settings.pairing" }
        if anchor.contains("transfer") || anchor.contains("webdav") { return "settings.transfer" }
        if anchor.contains("appearance") || anchor.contains("theme") { return "settings.appearance" }
        if anchor.contains("navigation") || anchor.contains("language") { return "settings.navigation" }
        if anchor.contains("privacy") || anchor.contains("notification") || anchor.contains("spotlight") { return "settings.privacy" }
        if anchor.contains("storage") || anchor.contains("backup") { return "settings.backup" }
        if anchor.contains("diagnostic") || anchor.contains("update") || anchor.contains("about") { return "settings.updates" }
        return switch entry.group {
        case .general: "settings.appearance"
        case .signingProtection: "settings.signing"
        case .connectivityServer: "settings.pairing"
        case .sourcesNetworkAutomation: "settings.sources"
        case .appearancePrivacyStorage: "settings.privacy"
        }
    }

    private func jumpToSection(_ target: String, using proxy: ScrollViewProxy) {
        highlightedSection = nil
        Task { @MainActor in
            await Task.yield()
            if reduceMotion {
                proxy.scrollTo(target, anchor: .top)
            } else {
                withAnimation(.snappy(duration: 0.22, extraBounce: 0.03)) {
                    proxy.scrollTo(target, anchor: .top)
                }
            }
            highlightedSection = target
            try? await Task.sleep(for: .milliseconds(1_200))
            if highlightedSection == target { highlightedSection = nil }
        }
    }

}
