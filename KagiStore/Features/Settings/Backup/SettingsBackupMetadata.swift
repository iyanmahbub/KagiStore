// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Storage
import SwiftData

struct SettingsBackupSnapshot: Codable, Sendable {
    struct Repository: Codable, Sendable {
        let id: UUID
        let name: String
        let url: URL
        let isFavorite: Bool
        let isVerifiedOfficial: Bool?
        let mirrorURL: URL?
        let isHiddenFromDiscover: Bool?
        let autoUpdateEnabled: Bool?
        let sortIndex: Int?
    }

    struct SigningPreset: Codable, Sendable {
        let id: UUID
        let name: String
        let certificateID: UUID?
        let randomizeBundleIdentifier: Bool
    }

    struct TweakMetadata: Codable, Sendable {
        let id: UUID
        let name: String
        let fileName: String
        let isEnabled: Bool
        let kind: String
        let sizeBytes: Int64
        let architectures: [String]
        let dependencies: [String]
        let requiresSubstrateLoader: Bool
        let importedAt: Date
    }

    let repositories: [Repository]
    let signingPresets: [SigningPreset]
    let tweaks: [TweakMetadata]
    let preferences: [String: Data]

    @MainActor
    static func capture(
        repositories: [StoredRepoSource],
        presets: [StoredSigningPreset],
        tweaks: [StoredTweak],
        includeRepositories: Bool,
        includePresets: Bool,
        includeTweaks: Bool,
        includePreferences: Bool
    ) throws -> Self {
        let repositoryRecords = includeRepositories ? repositories.map {
            Repository(
                id: $0.id,
                name: $0.name,
                url: $0.url,
                isFavorite: $0.isFavorite,
                isVerifiedOfficial: $0.isVerifiedOfficial,
                mirrorURL: $0.mirrorURL,
                isHiddenFromDiscover: $0.isHiddenFromDiscover,
                autoUpdateEnabled: $0.autoUpdateEnabled,
                sortIndex: $0.sortIndex
            )
        } : []
        let presetRecords = includePresets ? presets.map {
            SigningPreset(
                id: $0.id,
                name: $0.name,
                certificateID: $0.certificateID,
                randomizeBundleIdentifier: $0.randomizeBundleIdentifier
            )
        } : []
        let tweakRecords = includeTweaks ? tweaks.map {
            TweakMetadata(
                id: $0.id,
                name: $0.name,
                fileName: $0.fileURL.lastPathComponent,
                isEnabled: $0.isEnabled,
                kind: $0.kindRaw,
                sizeBytes: $0.sizeBytes,
                architectures: $0.architectures,
                dependencies: $0.dependencies,
                requiresSubstrateLoader: $0.requiresSubstrateLoader,
                importedAt: $0.importedAt
            )
        } : []
        let savedPreferences = includePreferences ? try preferenceSnapshot() : [:]
        return Self(
            repositories: repositoryRecords,
            signingPresets: presetRecords,
            tweaks: tweakRecords,
            preferences: savedPreferences
        )
    }

    @MainActor
    private static func preferenceSnapshot() throws -> [String: Data] {
        let defaults = UserDefaults.standard
        return try preferenceKeys.reduce(into: [:]) { result, key in
            guard let value = defaults.object(forKey: key),
                  PropertyListSerialization.propertyList(value, isValidFor: .binary) else { return }
            result[key] = try PropertyListSerialization.data(
                fromPropertyList: value,
                format: .binary,
                options: 0
            )
        }
    }

    @MainActor
    func apply(
        restoreRepositories: Bool,
        restorePresets: Bool,
        restoreTweaks: Bool,
        restorePreferences: Bool,
        context: ModelContext,
        tweakDirectory: URL
    ) throws -> (repositories: Int, presets: Int, tweaks: Int, preferences: Int) {
        let repositoryCount = restoreRepositories ? try importRepositories(into: context) : 0
        let presetCount = restorePresets ? try importPresets(into: context) : 0
        let tweakCount = restoreTweaks ? try importTweaks(into: context, directory: tweakDirectory) : 0
        let preferenceCount = restorePreferences ? importPreferences() : 0
        try context.save()
        return (repositoryCount, presetCount, tweakCount, preferenceCount)
    }

    @MainActor
    private func importRepositories(into context: ModelContext) throws -> Int {
        let existing = try context.fetch(FetchDescriptor<StoredRepoSource>())
        var existingIDs = Set(existing.map(\.id))
        var existingURLs = Set(existing.map(\.url))
        var importedCount = 0
        for record in repositories {
            guard let components = URLComponents(url: record.url, resolvingAgainstBaseURL: false),
                  ["http", "https"].contains(components.scheme?.lowercased() ?? ""),
                  components.host != nil,
                  existingIDs.insert(record.id).inserted,
                  existingURLs.insert(record.url).inserted else { continue }
            context.insert(StoredRepoSource(
                id: record.id,
                name: record.name,
                url: record.url,
                isFavorite: record.isFavorite,
                isVerifiedOfficial: nil,
                mirrorURL: record.mirrorURL,
                isHiddenFromDiscover: record.isHiddenFromDiscover,
                autoUpdateEnabled: record.autoUpdateEnabled,
                sortIndex: record.sortIndex
            ))
            importedCount += 1
        }
        return importedCount
    }

    @MainActor
    private func importPresets(into context: ModelContext) throws -> Int {
        let existing = try context.fetch(FetchDescriptor<StoredSigningPreset>())
        var existingIDs = Set(existing.map(\.id))
        var importedCount = 0
        for record in signingPresets where existingIDs.insert(record.id).inserted {
            context.insert(StoredSigningPreset(
                id: record.id,
                name: record.name,
                certificateID: record.certificateID,
                randomizeBundleIdentifier: record.randomizeBundleIdentifier
            ))
            importedCount += 1
        }
        return importedCount
    }

    @MainActor
    private func importTweaks(into context: ModelContext, directory: URL) throws -> Int {
        let existing = try context.fetch(FetchDescriptor<StoredTweak>())
        var existingIDs = Set(existing.map(\.id))
        let safeRoot = directory.standardizedFileURL
        var importedCount = 0
        for record in tweaks {
            guard !existingIDs.contains(record.id) else { continue }
            let fileURL = safeRoot.appendingPathComponent(record.fileName).standardizedFileURL
            guard fileURL.deletingLastPathComponent() == safeRoot,
                  !fileURL.pathExtension.isEmpty,
                  FileManager.default.fileExists(atPath: fileURL.path) else { continue }
            existingIDs.insert(record.id)
            context.insert(StoredTweak(
                id: record.id,
                name: record.name,
                fileURL: fileURL,
                isEnabled: record.isEnabled,
                kindRaw: record.kind,
                sizeBytes: record.sizeBytes,
                architectures: record.architectures,
                dependencies: record.dependencies,
                requiresSubstrateLoader: record.requiresSubstrateLoader,
                importedAt: record.importedAt
            ))
            importedCount += 1
        }
        return importedCount
    }

    @MainActor
    private func importPreferences() -> Int {
        var importedCount = 0
        for (key, data) in preferences where Self.preferenceKeys.contains(key) {
            guard let value = try? PropertyListSerialization.propertyList(
                from: data,
                options: [],
                format: nil
            ) else { continue }
            UserDefaults.standard.set(value, forKey: key)
            importedCount += 1
        }
        return importedCount
    }

    private static let preferenceKeys = [
        "preferredSigningEngine", "autoFallbackEnabled", "defaultP12Label", "defaultSigningTeamID",
        "developerDeviceName",
        "defaultCertificateID", "defaultAppleIDAccountID", "defaultBundleIDPrefix", "defaultBundleIDSuffix",
        "defaultEnableFilesAccess", "defaultLiquidGlassCompatibility", "defaultStripWatchApps",
        "defaultStripUnusedLocalizations", "defaultEntitlementPreset", "extensionSigningPolicy",
        "multiAppleIDEnabled", "ppqProtectionEnabled", "certificateRevocationGuardrail", "ocspCheckFrequencyHours",
        "signingRetryCount", "appearanceStyle", "appThemePreset", "syncAlternateIconToTheme",
        "glassSurfaceIntensity", "appLanguage", "reduceMotionInApp", "useIPadSidebarLayout",
        "useCustomAccent", "customAccentHex",
        "floatingActionDestination", "primaryTabOrder", "hiddenPrimaryTabs", "pinnedPrimaryTabs",
        "defaultLaunchTab", "homeDashboardLayout", "homePinnedAppIdentifiers", "hapticsEnabled",
        "navigationHapticsEnabled", "buttonHapticsEnabled",
        "completionHapticsEnabled", "errorHapticsEnabled", "expiryRemindersEnabled", "expiryReminderHours",
        "autoRefreshEnabled", "autoRefreshWindowDays", "autoRefreshIntervalHours", "keepAppsSigned",
        "selfHealRevokedApps", "automaticAppUpdatesEnabled", "wifiOnlyDownloads", "liveActivitiesEnabled",
        "anisetteServerMode", "anisetteServerPresetIndex", "anisetteCustomServerURL", "anisetteRequestTimeoutSeconds",
        "preferredTransportEngine", "externalManifestURL", "installationHandoffDelaySeconds", "appLockEnabled",
        "appLockTimeoutSeconds", "privacyBlurWhenInactive", "kagistore.update.channel", "libraryFileLayout",
        "diagnosticsLogRetention", "diagnostics.markdownSummary", "spotlightIndexingEnabled",
        "dnsDohServerURL", "dnsBootstrapAddresses", "dnsRouteAppleOCSPDomains", "sources.healthFilter",
        "searchRecentQueries", "search.keywordAlerts", "clipboardWatcherEnabled"
    ]
}
