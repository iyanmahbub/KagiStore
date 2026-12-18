import Foundation

/// The user-visible preferences KagiStore persists between launches.
public struct StoreConfiguration: Codable, Equatable, Sendable {
    /// How the app follows the system appearance.
    public enum Appearance: String, Codable, Sendable {
        case system, light, dark
    }

    /// When automatic refresh is allowed to run.
    public enum RefreshPolicy: String, Codable, Sendable {
        /// Only when the app is foregrounded.
        case manual
        /// Foreground plus a daily background opportunity.
        case automatic
        /// Refresh shortly before expiry whenever the app runs.
        case aggressive
    }

    /// Which delivery channel installs use by default.
    public enum InstallChannel: String, Codable, Sendable {
        /// Through the loopback tunnel to this device's services.
        case tunnel
        /// Through an `itms-services` manifest handoff.
        case ota
        /// Export the signed package to Files.
        case export
    }

    /// Which identity new signing runs reach for first.
    public enum IdentityPreference: String, Codable, Sendable {
        case certificate
        case appleID
    }

    public var appearance: Appearance
    public var refreshPolicy: RefreshPolicy
    public var preferredChannel: InstallChannel
    public var identityPreference: IdentityPreference
    /// Allow downloads over cellular data.
    public var allowsCellularDownloads: Bool
    /// Verify every download against the feed's published SHA-256.
    public var verifiesDownloads: Bool
    /// Number of days before expiry that "expiring soon" begins.
    public var refreshWarningDays: Int
    /// Anisette server used for Apple ID sessions; empty means "unset".
    public var anisetteServerURL: URL?
    /// Optional account relay used for Apple ID sign-in; empty means unset.
    public var accountRelayURL: URL?
    /// Loopback VPN address this device answers on.
    public var loopbackAddress: String
    /// Loopback VPN port the tunnel forwards to.
    public var loopbackPort: UInt16
    /// Preferred pairing record (device UDID) for installs.
    public var preferredPairingUDID: String?
    /// Show release notes from sources on Discover.
    public var showsSourceNews: Bool
    /// Keep signed packages on disk after a successful install.
    public var retainsSignedPackages: Bool

    public init(appearance: Appearance = .system,
                refreshPolicy: RefreshPolicy = .automatic,
                preferredChannel: InstallChannel = .tunnel,
                identityPreference: IdentityPreference = .certificate,
                allowsCellularDownloads: Bool = false,
                verifiesDownloads: Bool = true,
                refreshWarningDays: Int = 3,
                anisetteServerURL: URL? = nil,
                accountRelayURL: URL? = nil,
                loopbackAddress: String = "10.7.0.1",
                loopbackPort: UInt16 = 49152,
                preferredPairingUDID: String? = nil,
                showsSourceNews: Bool = true,
                retainsSignedPackages: Bool = false) {
        self.appearance = appearance
        self.refreshPolicy = refreshPolicy
        self.preferredChannel = preferredChannel
        self.identityPreference = identityPreference
        self.allowsCellularDownloads = allowsCellularDownloads
        self.verifiesDownloads = verifiesDownloads
        self.refreshWarningDays = refreshWarningDays
        self.anisetteServerURL = anisetteServerURL
        self.accountRelayURL = accountRelayURL
        self.loopbackAddress = loopbackAddress
        self.loopbackPort = loopbackPort
        self.preferredPairingUDID = preferredPairingUDID
        self.showsSourceNews = showsSourceNews
        self.retainsSignedPackages = retainsSignedPackages
    }

    public static let `default` = StoreConfiguration()
}

/// Persistence for [`StoreConfiguration`](StoreConfiguration).
public protocol ConfigurationStore: Sendable {
    func load() throws -> StoreConfiguration
    func save(_ configuration: StoreConfiguration) throws
}

/// Stores configuration as JSON in the app's Application Support directory.
public final class FileConfigurationStore: ConfigurationStore, @unchecked Sendable {
    private let fileURL: URL
    private let queue = DispatchQueue(label: "kagistore.configuration")

    public init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory,
                                               in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.fileURL = base
                .appendingPathComponent("KagiStore", isDirectory: true)
                .appendingPathComponent("configuration.json")
        }
    }

    public func load() throws -> StoreConfiguration {
        try queue.sync {
            guard FileManager.default.fileExists(atPath: fileURL.path) else {
                return .default
            }
            let data = try Data(contentsOf: fileURL)
            return try JSONDecoder().decode(StoreConfiguration.self, from: data)
        }
    }

    public func save(_ configuration: StoreConfiguration) throws {
        try queue.sync {
            let directory = fileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory,
                                                    withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(configuration).write(to: fileURL, options: .atomic)
        }
    }
}

/// An in-memory store for tests and previews.
public final class InMemoryConfigurationStore: ConfigurationStore, @unchecked Sendable {
    private let queue = DispatchQueue(label: "kagistore.configuration.memory")
    private var value: StoreConfiguration

    public init(initial: StoreConfiguration = .default) {
        self.value = initial
    }

    public func load() throws -> StoreConfiguration {
        queue.sync { value }
    }

    public func save(_ configuration: StoreConfiguration) throws {
        queue.sync { value = configuration }
    }
}
