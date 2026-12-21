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
    private var isApplyingRestore = false

    /// The configuration as last written, readable from non-isolated
    /// helpers such as the signing material provider.
    private static var currentConfiguration: StoreConfiguration = .default

    init(
        configuration: StoreConfiguration, configurationStore: ConfigurationStore,
        initialPersistenceError: String? = nil
    ) {
        self.configuration = configuration
        self.configurationStore = configurationStore
        self.persistenceError = initialPersistenceError
        Self.currentConfiguration = configuration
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
        get { InstallRequest.Channel(rawValue: configuration.preferredChannel.rawValue) ?? .tunnel }
        set { configuration.preferredChannel = StoreConfiguration.InstallChannel(rawValue: newValue.rawValue) ?? .tunnel }
    }

    var allowsCellularDownloads: Bool {
        get { configuration.allowsCellularDownloads }
        set { configuration.allowsCellularDownloads = newValue }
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
