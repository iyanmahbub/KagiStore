// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Storage
import SwiftUI

/// Build metadata, acknowledgements, support links, and a safe preference reset.
struct AboutSettingsSection: View {
    let container: AppContainer

    @State private var showingAcknowledgements = false
    @State private var showingSettingsResetConfirmation = false
    @State private var showingFinalResetConfirmation = false

    var body: some View {
        Section {
            LabeledContent("Version", value: container.configuration.version)
            LabeledContent("Build", value: container.configuration.buildNumber)
            LabeledContent("Environment", value: container.configuration.environmentName)
            Button("Open-Source Legal Notices") { showingAcknowledgements = true }
            Link("Source repository", destination: SettingsFeature.supportURL)
            Link("Feedback & issue reports", destination: SettingsFeature.feedbackURL)
            #if DEBUG || STAGING
            NavigationLink("Developer Menu") {
                DebugMenuView(logger: container.logger)
            }
            #endif
        } header: {
            Text("About")
        }
        .id("about.details")
        .sheet(isPresented: $showingAcknowledgements) {
            OpenSourceLegalNoticesView()
        }

        Section {
            Button("Reset app preferences", role: .destructive) {
                showingSettingsResetConfirmation = true
            }
            Text(
                "This does not remove Apple IDs, certificates, signing secrets, the Library, or backup files. "
                    + "Local transfer authentication is retained."
            )
                .font(.footnote)
                .foregroundStyle(.secondary)
        } header: {
            Text("Reset")
        }
        .id("about.reset")
        .confirmationDialog(
            "Reset app preferences?",
            isPresented: $showingSettingsResetConfirmation,
            titleVisibility: .visible
        ) {
            Button("Continue to Final Confirmation", role: .destructive) {
                showingFinalResetConfirmation = true
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                "Appearance, navigation, automation, and privacy preferences return to defaults. "
                    + "Local transfer authentication and installed DNS profiles are retained."
            )
        }
        .alert("Final Preference Reset", isPresented: $showingFinalResetConfirmation) {
            Button("Reset All Preferences", role: .destructive, action: resetPreferences)
            Button("Keep Preferences", role: .cancel) {}
        } message: {
            Text("This action cannot be undone. Keychain certificates and local Library files are preserved.")
        }
    }

    @MainActor
    private func resetPreferences() {
        for key in Self.resettablePreferenceKeys {
            UserDefaults.standard.removeObject(forKey: key)
        }
        container.tabs.resetNavigation()
        AppTheme.synchronizeAlternateIcon(for: .storeBlue)
        container.clipboardWatcher.setEnabled(true)
        container.downloads.setLiveActivitiesEnabled(true)
        container.autoRefreshScheduler.setEnabled(true)
        Task {
            await container.indexLibraryForSpotlight()
            await container.logger.setCapacity(200)
            await container.scheduleExpiryReminders()
        }
    }

    private static let resettablePreferenceKeys = [
        "preferredSigningEngine",
        "autoFallbackEnabled",
        "defaultP12Label",
        "defaultSigningTeamID",
        "defaultCertificateID",
        "certificateRevocationGuardrail",
        "defaultAppleIDAccountID",
        "defaultBundleIDPrefix",
        "defaultBundleIDSuffix",
        "defaultEnableFilesAccess",
        "defaultLiquidGlassCompatibility",
        "defaultStripWatchApps",
        "defaultStripUnusedLocalizations",
        "developerDeviceName",
        "defaultEntitlementPreset",
        "extensionSigningPolicy",
        "multiAppleIDEnabled",
        "ppqProtectionEnabled",
        "ocspCheckFrequencyDays",
        "ocspCheckFrequencyHours",
        "signingRetryCount",
        "batchSigningConcurrency",
        "preferredTransportEngine",
        "externalManifestURL",
        "installationHandoffDelaySeconds",
        "activeContainerProfileID",
        "sources.sortOrder",
        "kagistore.update.channel",
        "anisetteServerMode",
        "anisetteServerPresetIndex",
        "anisetteCustomServerURL",
        "anisetteRequestTimeoutSeconds",
        "dnsDohServerURL",
        "dnsBootstrapAddresses",
        "dnsRouteAppleOCSPDomains",
        AppTheme.presetStorageKey,
        AppTheme.syncIconStorageKey,
        "appearanceStyle",
        "glassSurfaceIntensity",
        "appLanguage",
        "reduceMotionInApp",
        "useIPadSidebarLayout",
        "useCustomAccent",
        "customAccentHex",
        "floatingActionDestination",
        "defaultLaunchTab",
        "homeDashboardLayout",
        "homePinnedAppIdentifiers",
        "searchRecentQueries",
        "search.keywordAlerts",
        "sources.healthFilter",
        "clipboardWatcherEnabled",
        "libraryFileLayout",
        "autoRefreshEnabled",
        "autoRefreshWindowDays",
        "autoRefreshIntervalHours",
        "liveActivitiesEnabled",
        "hapticsEnabled",
        "navigationHapticsEnabled",
        "buttonHapticsEnabled",
        "completionHapticsEnabled",
        "errorHapticsEnabled",
        "expiryRemindersEnabled",
        "expiryReminderHours",
        "keepAppsSigned",
        "selfHealRevokedApps",
        "automaticAppUpdatesEnabled",
        "wifiOnlyDownloads",
        "automaticInstallWindowEnabled",
        "automaticInstallWindowStartHour",
        "automaticInstallWindowEndHour",
        "appLockEnabled",
        "appLockTimeoutSeconds",
        "privacyBlurWhenInactive",
        "spotlightIndexingEnabled",
        "diagnosticsLogRetention",
        "diagnostics.markdownSummary"
    ]
}
