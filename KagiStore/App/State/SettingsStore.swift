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
            try? configurationStore.save(configuration)
        }
    }

    private let configurationStore: ConfigurationStore

    /// The configuration as last written, readable from non-isolated
    /// helpers such as the signing material provider.
    private static var currentConfiguration: StoreConfiguration = .default

    init(configuration: StoreConfiguration, configurationStore: ConfigurationStore) {
        self.configuration = configuration
        self.configurationStore = configurationStore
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

    var anisetteServerURL: URL? {
        get { configuration.anisetteServerURL }
        set { configuration.anisetteServerURL = newValue }
    }

    var accountRelayURL: URL? {
        get { configuration.accountRelayURL }
        set { configuration.accountRelayURL = newValue }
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
