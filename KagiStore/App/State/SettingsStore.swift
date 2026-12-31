//
//  SettingsStore.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import SwiftUI
import KagiStoreKit

/// Persists and publishes the user's configuration.
@MainActor
final class SettingsStore: ObservableObject {
    @Published var configuration: StoreConfiguration {
        didSet {
            guard configuration != oldValue else { return }
            Self.currentConfiguration = configuration
            publishSigningPolicy(configuration)
            guard !isApplyingRestore else { return }
            do {
                try configurationStore.save(configuration)
                persistenceError = nil
            } catch {
                persistenceError = "Settings changed for this session but could not be saved. Check available storage and try again."
                StoreLog.shared.error("settings", "Configuration could not be persisted.")
            }
        }
    }
    @Published private(set) var persistenceError: String?

    private let configurationStore: ConfigurationStore
    let signingPolicyStore: SigningPolicyStore
    private var isApplyingRestore = false

    /// The configuration as last written, readable from non-isolated
    /// helpers such as the signing material provider.
    private static var currentConfiguration: StoreConfiguration = .default

    init(
        configuration: StoreConfiguration, configurationStore: ConfigurationStore,
        signingPolicyStore: SigningPolicyStore? = nil,
        initialPersistenceError: String? = nil
    ) {
        self.configuration = configuration
        self.configurationStore = configurationStore
        self.signingPolicyStore =
            signingPolicyStore
            ?? SigningPolicyStore(
                Self.policySnapshot(for: configuration))
        self.persistenceError = initialPersistenceError
        Self.currentConfiguration = configuration
        publishSigningPolicy(configuration)
    }

    private func publishSigningPolicy(_ configuration: StoreConfiguration) {
        signingPolicyStore.update(Self.policySnapshot(for: configuration))
    }

    private static func policySnapshot(
        for configuration: StoreConfiguration
    ) -> SigningPolicySnapshot {
        let preset = configuration.signingPresets.first {
            $0.id == configuration.activeSigningPresetID && $0.isApplicable
        }
        return SigningPolicySnapshot(
            configuration: SigningConfiguration(
                selection: configuration.signingMode,
                allowFallback: configuration.allowSigningFallback,
                verifyAfterSigning: true),
            presetID: preset?.id,
            presetName: preset?.name)
    }

    /// Snapshot for code that runs outside the main actor.
    static var snapshot: StoreConfiguration { currentConfiguration }

    // MARK: - Convenience accessors

    var appearance: StoreConfiguration.Appearance {
        get { configuration.appearance }
        set { configuration.appearance = newValue }
    }

    var refreshPolicy: StoreConfiguration.RefreshPolicy {
        get { configuration.refreshPolicy }
        set { configuration.refreshPolicy = newValue }
    }

    var preferredChannel: InstallRequest.Channel {
        get { InstallRequest.Channel(rawValue: configuration.preferredChannel.rawValue) ?? .ota }
        set { configuration.preferredChannel = StoreConfiguration.InstallChannel(rawValue: newValue.rawValue) ?? .ota }
    }

    var allowsCellularDownloads: Bool {
        get { configuration.allowsCellularDownloads }
        set { configuration.allowsCellularDownloads = newValue }
    }

    var activeSigningPreset: SigningPreset? {
        configuration.signingPresets.first {
            $0.id == configuration.activeSigningPresetID && $0.isApplicable
        }
    }

    var effectiveSigningPolicy: SigningPolicySnapshot {
        signingPolicyStore.snapshot()
    }

    var verifiesDownloads: Bool {
        get { configuration.verifiesDownloads }
        set { configuration.verifiesDownloads = newValue }
    }

    var showsSourceNews: Bool {
        get { configuration.showsSourceNews }
        set { configuration.showsSourceNews = newValue }
    }

    var retainsSignedPackages: Bool {
        get { configuration.retainsSignedPackages }
        set { configuration.retainsSignedPackages = newValue }
    }

    var automaticallySignPackages: Bool {
        get { configuration.automaticallySignPackages }
        set { configuration.automaticallySignPackages = newValue }
    }

    var useNovaDNSDynamic: Bool {
        get { configuration.useNovaDNSDynamic }
        set { configuration.useNovaDNSDynamic = newValue }
    }

    var anisetteServerURL: URL? {
        get { configuration.anisetteServerURL }
        set { configuration.anisetteServerURL = newValue }
    }

    var accountRelayURL: URL? {
        get { configuration.accountRelayURL }
        set { configuration.accountRelayURL = newValue }
    }

    func setSigningMode(_ selection: SigningBackendSelection) {
        guard SigningBackendSelection.allCases.contains(selection) else { return }
        var updated = configuration
        updated.signingMode = selection
        updated.activeSigningPresetID = nil
        configuration = updated
    }

    func setSigningFallbackAllowed(_ allowed: Bool) {
        var updated = configuration
        updated.allowSigningFallback = allowed
        updated.activeSigningPresetID = nil
        configuration = updated
    }

    /// Saves the current shared signing backend policy as a named preset.
    /// Presets never disable the mandatory output verification stage.
    func saveSigningPreset(named name: String) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 48,
            !trimmed.unicodeScalars.contains(where: {
                CharacterSet.controlCharacters.contains($0)
            })
        else {
            throw StoreError.preconditionFailed(
                "Preset names must be 1–48 visible characters.")
        }
        var presets = configuration.signingPresets
        let existingIndex = presets.firstIndex {
            $0.name.compare(
                trimmed, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }
        let savedPreset: SigningPreset
        if let existingIndex {
            let existing = presets[existingIndex]
            savedPreset = SigningPreset(
                id: existing.id,
                name: trimmed,
                selection: configuration.signingMode,
                allowFallback: configuration.allowSigningFallback,
                verifyAfterSigning: true)
            presets[existingIndex] = savedPreset
        } else {
            guard presets.count < 16 else {
                throw StoreError.preconditionFailed("You can save up to 16 signing presets.")
            }
            savedPreset = SigningPreset(
                name: trimmed,
                selection: configuration.signingMode,
                allowFallback: configuration.allowSigningFallback,
                verifyAfterSigning: true)
            presets.append(savedPreset)
        }
        var updated = configuration
        updated.signingPresets = presets.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
        updated.activeSigningPresetID = savedPreset.id
        try restoreConfiguration(updated)
    }

    /// Applies a saved preset to the same settings read by InstallPipeline.
    func applySigningPreset(_ presetID: UUID) throws {
        guard let preset = configuration.signingPresets.first(where: { $0.id == presetID }) else {
            throw StoreError.preconditionFailed("That signing preset is no longer available.")
        }
        guard preset.isApplicable else {
            throw StoreError.preconditionFailed(
                "This preset uses an unavailable backend or does not require verification. Edit or delete it before applying.")
        }
        var updated = configuration
        updated.signingMode = preset.selection
        updated.allowSigningFallback = preset.allowFallback
        updated.activeSigningPresetID = preset.id
        try restoreConfiguration(updated)
    }

    func deleteSigningPreset(_ presetID: UUID) throws {
        var updated = configuration
        let originalCount = updated.signingPresets.count
        updated.signingPresets.removeAll { $0.id == presetID }
        if updated.activeSigningPresetID == presetID {
            updated.activeSigningPresetID = nil
        }
        guard updated.signingPresets.count != originalCount else {
            throw StoreError.preconditionFailed("That signing preset no longer exists.")
        }
        try restoreConfiguration(updated)
    }

    func pinnedSigningIdentityReference(for bundleIdentifier: String) -> String? {
        configuration.signingIdentityReferencesByBundleIdentifier[bundleIdentifier]
    }

    /// Saves or removes an exact public-certificate fingerprint for one app.
    /// A stale reference is retained until the user explicitly replaces or
    /// clears it; callers must not silently fall back to another identity.
    func setPinnedSigningIdentityReference(
        _ reference: String?, for bundleIdentifier: String
    ) throws {
        guard BundleIdentifierPolicy.isValid(bundleIdentifier) else {
            throw StoreError.preconditionFailed("That bundle identifier is invalid.")
        }
        var updated = configuration
        if let reference {
            let normalized = reference.lowercased()
            guard normalized.count == 64,
                normalized.utf8.allSatisfy({
                    (48...57).contains($0) || (97...102).contains($0)
                })
            else {
                throw StoreError.preconditionFailed("The certificate reference is invalid.")
            }
            if updated.signingIdentityReferencesByBundleIdentifier[bundleIdentifier] == nil,
                updated.signingIdentityReferencesByBundleIdentifier.count >= 500
            {
                throw StoreError.preconditionFailed("You can remember signing identities for up to 500 apps.")
            }
            updated.signingIdentityReferencesByBundleIdentifier[bundleIdentifier] = normalized
        } else {
            updated.signingIdentityReferencesByBundleIdentifier.removeValue(
                forKey: bundleIdentifier)
        }
        try restoreConfiguration(updated)
    }

    /// Writes a backup configuration before publishing it. A persistence
    /// failure leaves the current in-memory settings unchanged.
    func restoreConfiguration(_ restored: StoreConfiguration) throws {
        try configurationStore.save(restored)
        isApplyingRestore = true
        configuration = restored
        isApplyingRestore = false
        persistenceError = nil
    }

    /// Applies a fresh default configuration (used by "Reset settings").
    func reset() {
        configuration = .default
    }
}

extension StoreConfiguration.Appearance {
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}
