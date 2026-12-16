// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Storage

/// Resets only persisted user preferences; account records, Keychain items, certificates,
/// pairing files, repositories, and Library content are deliberately not touched.
enum SettingsPreferenceReset {
    static let keys = [
        "preferredSigningEngine", "autoFallbackEnabled", "defaultP12Label", "defaultSigningTeamID",
        "developerDeviceName", "defaultCertificateID", "defaultAppleIDAccountID", "defaultBundleIDPrefix",
        "defaultBundleIDSuffix", "defaultEnableFilesAccess", "defaultLiquidGlassCompatibility",
        "defaultStripWatchApps", "defaultStripUnusedLocalizations", "defaultEntitlementPreset",
        "extensionSigningPolicy", "multiAppleIDEnabled", "ppqProtectionEnabled",
        "certificateRevocationGuardrail", "ocspCheckFrequencyHours", "signingRetryCount",
        SettingsStorageKeys.signedArchiveRetentionPolicy,
        "appearanceStyle", "appThemePreset", "structuralSurfaceTheme", "syncAlternateIconToTheme",
        "pureBlackDarkTheme", "toolTileArtStyle", "preferredImportAction", "glassSurfaceIntensity",
        "appLanguage", "reduceMotionInApp", "useIPadSidebarLayout", "useCustomAccent", "customAccentHex",
        "primaryTabOrder", "hiddenPrimaryTabs", "pinnedPrimaryTabs", "defaultLaunchTab",
        "homeDashboardLayout", "homePinnedAppIdentifiers", "hapticsEnabled", "navigationHapticsEnabled",
        "buttonHapticsEnabled", "completionHapticsEnabled", "errorHapticsEnabled", "expiryRemindersEnabled",
        "expiryReminderHours", "autoRefreshEnabled", "autoRefreshWindowDays", "autoRefreshIntervalHours",
        "keepAppsSigned", "selfHealRevokedApps", "automaticAppUpdatesEnabled", "wifiOnlyDownloads",
        "automaticInstallWindowEnabled", "automaticInstallWindowStartHour", "automaticInstallWindowEndHour",
        "liveActivitiesEnabled", "anisetteServerMode", "anisetteServerPresetIndex", "anisetteCustomServerURL",
        "anisetteRequestTimeoutSeconds", "preferredTransportEngine", "externalManifestURL",
        "installationHandoffDelaySeconds", "appLockEnabled", "appLockTimeoutSeconds", "privacyBlurWhenInactive",
        "kagistore.update.channel", "libraryFileLayout", "diagnosticsLogRetention", "diagnostics.markdownSummary",
        "spotlightIndexingEnabled", "dnsDohServerURL", "dnsBootstrapAddresses", "dnsRouteAppleOCSPDomains",
        "sources.healthFilter", "searchRecentQueries", "search.keywordAlerts", "clipboardWatcherEnabled",
        "settings.workflowPreset",
        "liveActivitiesEnabled", "autoRefreshEnabled", "loopbackTunnel.enabled", "transferBasicAuthEnabled"
    ]

    @MainActor
    static func apply(container: AppContainer) {
        let defaults = UserDefaults.standard
        for key in keys { defaults.removeObject(forKey: key) }
        container.tabs.resetNavigation()
        AppTheme.synchronizeAlternateIcon(for: .storeBlue)
        container.clipboardWatcher.setEnabled(false)
        container.downloads.setLiveActivitiesEnabled(true)
        container.autoRefreshScheduler.setEnabled(true)
        Task {
            await container.loopbackTunnelServer.stop()
            await container.indexLibraryForSpotlight()
            await container.logger.setCapacity(200)
            await container.diagnostics.setCapacity(200)
            await container.scheduleExpiryReminders()
        }
    }
}
