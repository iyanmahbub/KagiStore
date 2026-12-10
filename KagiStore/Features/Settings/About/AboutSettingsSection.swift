// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Storage
import SwiftUI

/// Build metadata, acknowledgements, support links, and a safe preference reset.
struct AboutSettingsSection: View {
    let container: AppContainer

    @State private var showingAcknowledgements = false
    @State private var showingSettingsResetConfirmation = false

    var body: some View {
        Section("About") {
            LabeledContent("Version", value: container.configuration.version)
            LabeledContent("Build", value: container.configuration.buildNumber)
            LabeledContent("Environment", value: container.configuration.environmentName)
            Button("Acknowledgements") { showingAcknowledgements = true }
            Link("Source repository", destination: SettingsFeature.supportURL)
            Link("Feedback & issue reports", destination: SettingsFeature.feedbackURL)
            #if DEBUG || STAGING
            NavigationLink("Developer Menu") {
                DebugMenuView(logger: container.logger)
            }
            #endif
        }
        .id("about.details")
        .sheet(isPresented: $showingAcknowledgements) {
            AcknowledgementsSheet(usesZsign: true)
        }

        Section("Reset") {
            Button("Reset app preferences", role: .destructive) {
                showingSettingsResetConfirmation = true
            }
            Text(
                "This does not remove Apple IDs, certificates, signing secrets, the Library, or backup files. "
                    + "Local transfer authentication is retained."
            )
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .id("about.reset")
        .confirmationDialog(
            "Reset app preferences?",
            isPresented: $showingSettingsResetConfirmation,
            titleVisibility: .visible
        ) {
            Button("Reset Preferences", role: .destructive, action: resetPreferences)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                "Appearance, navigation, automation, and privacy preferences return to defaults. "
                    + "Local transfer authentication and installed DNS profiles are retained."
            )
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
        }
    }

    private static let resettablePreferenceKeys = [
        "preferredSigningEngine",
        "autoFallbackEnabled",
        "defaultP12Label",
        "defaultSigningTeamID",
        "developerDeviceName",
        "defaultEntitlementPreset",
        "extensionSigningPolicy",
        "multiAppleIDEnabled",
        "ppqProtectionEnabled",
        "ocspCheckFrequencyDays",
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
        "useCustomAccent",
        "customAccentHex",
        "floatingActionDestination",
        "clipboardWatcherEnabled",
        "libraryFileLayout",
        "autoRefreshEnabled",
        "autoRefreshWindowDays",
        "autoRefreshIntervalHours",
        "liveActivitiesEnabled",
        "hapticsEnabled",
        "appLockEnabled",
        "appLockTimeoutSeconds",
        "privacyBlurWhenInactive",
        "spotlightIndexingEnabled",
        "diagnosticsLogRetention",
        "diagnostics.markdownSummary"
    ]
}

/// Third-party license summary.
struct AcknowledgementsSheet: View {
    let usesZsign: Bool

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Libraries") {
                    AcknowledgementRow(name: "zsign", license: "MIT", detail: "Mach-O signing pipeline.")
                    AcknowledgementRow(name: "Zstandard",
                                       license: "BSD-3-Clause",
                                       detail: "zstd decompression for Debian tweaks.")
                    AcknowledgementRow(name: "OpenSSL",
                                       license: "Apache-2.0",
                                       detail: "PKCS#12 and CMS operations used by zsign.")
                }
                Section("Notices") {
                    Text("""
    KagiStore does not ship Apple certificates or provisioning profiles. Signing identities
    must be supplied by the user or generated from their own Apple ID.
    """)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Acknowledgements")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

private struct AcknowledgementRow: View {
    let name: String
    let license: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(name).font(.subheadline.weight(.semibold))
                Spacer(minLength: 0)
                Text(license).font(.caption2).foregroundStyle(.secondary)
            }
            Text(detail).font(.caption).foregroundStyle(.secondary)
        }
    }
}
