// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreNetwork
import Storage
import SwiftUI
import UIKit

struct SettingsAppearanceWorkflowSection: View {
    @Binding var highlightedSection: String?
    @AppStorage(AppTheme.pureBlackDarkThemeStorageKey) private var oledBlack = false
    @AppStorage("reduceMotionInApp") private var reduceMotionOverride = false
    @AppStorage(AppTheme.surfaceThemeStorageKey) private var surfaceTheme = AppTheme.SurfaceTheme.crystalLiquidGlass.rawValue
    @AppStorage(AppTheme.preferredImportActionStorageKey)
    private var preferredImportAction = ThemeVisualProfile.PreferredImportAction.browseFiles.rawValue

    private var forceGlass: Binding<Bool> {
        Binding(get: { surfaceTheme == AppTheme.SurfaceTheme.crystalLiquidGlass.rawValue }, set: { enabled in
            surfaceTheme = enabled ? AppTheme.SurfaceTheme.crystalLiquidGlass.rawValue : AppTheme.SurfaceTheme.oledMatrixGrid.rawValue
        })
    }

    var body: some View {
        Section {
            SettingsWorkflowCard(isHighlighted: highlightedSection == "settings.appearance") {
                SettingsWorkflowToggleRow(title: "Liquid Glass Surface", detail: "Switch between native glass and OLED Matrix surfaces", symbol: "square.3.layers.3d", tint: .cyan, isOn: forceGlass)
                SettingsRowSeparator()
                SettingsWorkflowToggleRow(title: "OLED Black", detail: "Use pure black primary surfaces in Dark Mode", symbol: "circle.lefthalf.filled", tint: .purple, isOn: $oledBlack)
                SettingsRowSeparator()
                SettingsWorkflowToggleRow(title: "Reduce Motion Override", detail: "Reduce app-controlled decorative movement", symbol: "figure.walk.motion", tint: .orange, isOn: $reduceMotionOverride)
                SettingsRowSeparator()
                SettingsWorkflowRow("Surface Theme", detail: "Default, Midnight, Emerald, or Sunset palette", symbol: "paintpalette.fill", tint: .pink) {
                    SettingsAdvancedSettingsView(page: .appearance, container: nil)
                }
                SettingsRowSeparator()
                SettingsWorkflowRow("Accent & App Icon", detail: "Choose accent colors and a compatible Home Screen icon", symbol: "app.badge.fill", tint: .blue) {
                    SettingsAdvancedSettingsView(page: .appearance, container: nil)
                }
                SettingsRowSeparator()
                SettingsWorkflowRow("Tool Tile Style", detail: "Choose the visual treatment for tool tiles", symbol: "square.grid.2x2.fill", tint: .indigo) {
                    SettingsAdvancedSettingsView(page: .appearance, container: nil)
                }
                SettingsRowSeparator()
                HStack(spacing: 11) {
                    SettingsWorkflowBadge(symbol: "hand.tap.fill", tint: .teal)
                    Text("Preferred + action")
                        .font(.subheadline.weight(.semibold))
                    Spacer(minLength: 4)
                    Picker("Preferred + action", selection: $preferredImportAction) {
                        ForEach(ThemeVisualProfile.PreferredImportAction.allCases) { action in
                            Text(action.title).tag(action.rawValue)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .accessibilityIdentifier("settings.preferredImportAction")
                }
                .frame(minHeight: 48)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
            }
            .modifier(SettingsJumpPulse(isActive: highlightedSection == "settings.appearance"))
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 5, leading: 14, bottom: 8, trailing: 14))
        } header: { Text("APPEARANCE") }
        .id("settings.appearance")
    }
}

struct SettingsNavigationWorkflowSection: View {
    let container: AppContainer
    @Binding var highlightedSection: String?
    @AppStorage("defaultLaunchTab") private var launchTab = AppTab.home.rawValue
    @AppStorage("navigationHapticsEnabled") private var navigationHaptics = true
    @AppStorage("buttonHapticsEnabled") private var buttonHaptics = true
    @AppStorage("completionHapticsEnabled") private var completionHaptics = true
    @AppStorage("errorHapticsEnabled") private var alertHaptics = true
    @AppStorage("appLanguage") private var language = SettingsLanguage.system.rawValue

    var body: some View {
        Section {
            SettingsWorkflowCard(isHighlighted: highlightedSection == "settings.navigation") {
                SettingsWorkflowInfoRow(title: "Default Launch Tab", value: AppTab(rawValue: launchTab)?.title ?? "Home", symbol: "house.fill", tint: .blue)
                SettingsRowSeparator()
                SettingsWorkflowRow(
                    "Storefront Navigation",
                    detail: "Today, Games, Apps, Signer, and Search in a fixed five-tab layout",
                    symbol: "rectangle.bottomthird.inset.filled",
                    tint: .teal
                ) {
                    SettingsAdvancedSettingsView(page: .navigation, container: container)
                }
                SettingsRowSeparator()
                SettingsWorkflowInfoRow(title: "Haptics", value: [navigationHaptics, buttonHaptics, completionHaptics, alertHaptics].allSatisfy { $0 } ? "All enabled" : "Custom", symbol: "waveform", tint: .purple)
                SettingsRowSeparator()
                VStack(alignment: .leading, spacing: 7) {
                    Text("Language").font(.subheadline.weight(.semibold))
                    Picker("Language", selection: $language) {
                        ForEach(SettingsLanguage.allCases) { item in Text(item.title).tag(item.rawValue) }
                    }
                    .pickerStyle(.menu)
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                SettingsRowSeparator()
                SettingsWorkflowRow("Locale & Number Format", detail: "Preview language, number, and right-to-left layout", symbol: "character.book.closed.fill", tint: .orange) {
                    SettingsAdvancedSettingsView(page: .navigation, container: container)
                }
            }
            .modifier(SettingsJumpPulse(isActive: highlightedSection == "settings.navigation"))
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 5, leading: 14, bottom: 8, trailing: 14))
        } header: { Text("NAVIGATION & LANGUAGE") }
        .id("settings.navigation")
    }
}

struct SettingsPrivacyWorkflowSection: View {
    let container: AppContainer
    @Binding var highlightedSection: String?
    @AppStorage("appLockEnabled") private var appLockEnabled = false
    @AppStorage("privacyBlurWhenInactive") private var privacyMask = false
    @AppStorage("spotlightIndexingEnabled") private var spotlightIndexing = true
    @AppStorage("liveActivitiesEnabled") private var liveActivities = true

    var body: some View {
        Section {
            SettingsWorkflowCard(isHighlighted: highlightedSection == "settings.privacy") {
                SettingsWorkflowToggleRow(title: "Face ID App Lock", detail: "Require device-owner authentication", symbol: "faceid", tint: .green, isOn: $appLockEnabled)
                SettingsRowSeparator()
                SettingsWorkflowToggleRow(title: "Privacy Mask", detail: "Blur sensitive content when KagiStore is inactive", symbol: "eye.slash.fill", tint: .purple, isOn: $privacyMask)
                SettingsRowSeparator()
                SettingsWorkflowToggleRow(title: "Spotlight Library Indexing", detail: "Index non-sensitive app metadata only", symbol: "magnifyingglass", tint: .blue, isOn: $spotlightIndexing)
                    .onChange(of: spotlightIndexing) { _, _ in Task { await container.indexLibraryForSpotlight() } }
                SettingsRowSeparator()
                SettingsWorkflowToggleRow(title: "Live Activities (Downloads & Pairing)", detail: "Show supported progress on the Lock Screen", symbol: "waveform.path", tint: .orange, isOn: $liveActivities)
                    .onChange(of: liveActivities) { _, enabled in container.downloads.setLiveActivitiesEnabled(enabled) }
                SettingsRowSeparator()
                SettingsWorkflowRow("Notification Preferences", detail: "Expiry reminders, revocation alerts, catalogs, and keywords", symbol: "bell.badge.fill", tint: .red) {
                    SettingsAdvancedSettingsView(page: .privacy, container: container)
                }
            }
            .modifier(SettingsJumpPulse(isActive: highlightedSection == "settings.privacy"))
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 5, leading: 14, bottom: 8, trailing: 14))
        } header: { Text("PRIVACY & NOTIFICATIONS") }
        .id("settings.privacy")
    }
}

struct SettingsBackupStorageWorkflowSection: View {
    let container: AppContainer
    @Binding var highlightedSection: String?

    var body: some View {
        Section {
            SettingsWorkflowCard(isHighlighted: highlightedSection == "settings.backup") {
                SettingsWorkflowRow("Backup & Restore Preferences", detail: "Encrypted backup excludes secrets from ordinary preference exports", symbol: "lock.doc.fill", tint: .green) {
                    SettingsAdvancedSettingsView(page: .backup, container: container)
                }
                SettingsRowSeparator()
                SettingsWorkflowRow("Storage Cleanup", detail: "Measure caches, archives, and temporary workspaces", symbol: "internaldrive.fill", tint: .blue) {
                    SettingsAdvancedSettingsView(page: .backup, container: container)
                }
            }
            .modifier(SettingsJumpPulse(isActive: highlightedSection == "settings.backup"))
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 5, leading: 14, bottom: 8, trailing: 14))
        } header: { Text("BACKUP & STORAGE") }
        .id("settings.backup")
    }
}

struct SettingsUpdatesDiagnosticsWorkflowSection: View {
    let container: AppContainer
    @Binding var highlightedSection: String?
    @Binding var logEntries: [String]
    @Binding var showingLogs: Bool
    @AppStorage("kagistore.update.channel") private var updateChannel = "stable"
    @AppStorage("autoRefreshEnabled") private var backgroundSyncEnabled = true

    var body: some View {
        Section {
            SettingsWorkflowCard(isHighlighted: highlightedSection == "settings.updates") {
                VStack(alignment: .leading, spacing: 7) {
                    Text("Software Update Channel").font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    SettingsWorkflowCapsulePicker(title: "", options: [
                        SettingsWorkflowChoice(title: "Stable", value: "stable"),
                        SettingsWorkflowChoice(title: "Beta-RC", value: "betaRC"),
                        SettingsWorkflowChoice(title: "Nightly-Dev", value: "nightlyDev")
                    ], selection: $updateChannel)
                    Toggle("Background Sync", isOn: $backgroundSyncEnabled)
                        .onChange(of: backgroundSyncEnabled) { _, enabled in
                            container.autoRefreshScheduler.setEnabled(enabled)
                        }
                        .accessibilityIdentifier("settings.backgroundSync")
                }
                .padding(.vertical, 5)
                SettingsRowSeparator()
                SettingsWorkflowRow("Fix My Connection", detail: "Run local network and server diagnostics", symbol: "stethoscope", tint: .blue) {
                    ConnectionDiagnosticsView(container: container)
                }
                SettingsRowSeparator()
                SettingsWorkflowButtonRow(title: "Activity Logs", detail: "Open the redacted operation ledger", symbol: "waveform.path.ecg", tint: .purple, isDisabled: false) {
                    Task { logEntries = await container.logger.snapshot(limit: 500); showingLogs = true }
                }
                SettingsRowSeparator()
                SettingsWorkflowRow("Run Self-Test", detail: "Check core local workflows", symbol: "checkmark.seal", tint: .green) {
                    SettingsAdvancedSettingsView(page: .updates, container: container)
                }
                SettingsRowSeparator()
                SettingsWorkflowRow("Export Diagnostic Report", detail: "Create a privacy-safe report", symbol: "square.and.arrow.up", tint: .orange) {
                    SettingsAdvancedSettingsView(page: .updates, container: container)
                }
                SettingsRowSeparator()
                SettingsWorkflowRow("Release Feed Settings", detail: "Pinned sources, update timing, verification, and token storage", symbol: "arrow.down.app.fill", tint: .indigo) {
                    SettingsAdvancedSettingsView(page: .updates, container: container)
                }
            }
            .modifier(SettingsJumpPulse(isActive: highlightedSection == "settings.updates"))
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 5, leading: 14, bottom: 8, trailing: 14))
        } header: { Text("UPDATES & DIAGNOSTICS") }
        .id("settings.updates")
    }
}

struct SettingsAboutAndResetWorkflowSection: View {
    let container: AppContainer

    var body: some View {
        Section {
            SettingsWorkflowCard {
                SettingsWorkflowRow("About KagiStore", detail: "Version, build, branch, signing engines, and acknowledgments", symbol: "info.circle.fill", tint: .blue) {
                    AboutScreen(container: container)
                }
                SettingsRowSeparator()
                SettingsWorkflowRow("Open-Source Acknowledgments", detail: "Review bundled notices and licenses", symbol: "doc.text.magnifyingglass", tint: .purple) {
                    AboutScreen(container: container, showAcknowledgmentsOnOpen: true)
                }
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 5, leading: 14, bottom: 8, trailing: 14))
        } header: { Text("ABOUT KAGISTORE") }

        Section {
            SettingsPreferenceResetButton(container: container)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 5, leading: 14, bottom: 8, trailing: 14))
        }
    }
}
