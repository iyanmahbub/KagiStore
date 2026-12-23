//
//  StoreConfiguration.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// The user-visible preferences KagiStore persists between launches.
public struct StoreConfiguration: Codable, Equatable, Sendable {
    /// How the app follows the system appearance.
    public enum Appearance: String, Codable, Sendable {
        case system, light, dark
    }

    /// Controls automatic source checks when the app is foregrounded.
    public enum RefreshPolicy: String, Codable, Sendable {
        /// Never refresh automatically; the user must request a refresh.
        case manual
        /// Check enabled sources at most once per day while opening the app.
        case automatic
        /// Check enabled sources at most once every 15 minutes while in use.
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
    /// How the library list orders its rows.
    public var librarySort: LibrarySort
    /// Refuse downloads larger than the guard limit.
    public var enforcesDownloadLimit: Bool
    /// Re-check profile expiry when the app returns to the foreground.
    public var expiryRecheckOnActive: Bool
    /// Which signing backend installs use by default.
    public var signingMode: SigningBackendSelection
    /// Whether an explicit backend may fall back to another capable signer after failure.
    public var allowSigningFallback: Bool
    /// Active preset attribution; nil means the mode was set independently.
    public var activeSigningPresetID: UUID?
    /// Named backend configurations saved from Signing Studio.
    public var signingPresets: [SigningPreset]
    /// Exact certificate fingerprints preferred for explicit per-app Signing
    /// Studio runs. These are public certificate hashes, never key material.
    public var signingIdentityReferencesByBundleIdentifier: [String: String]
    /// Opt in to queueing an export-only signing job after a package import or download.
    public var automaticallySignPackages: Bool
    /// Repeatedly request NovaDNS Dynamic PPQ during tunnel/OTA install jobs.
    public var useNovaDNSDynamic: Bool

    public init(
        appearance: Appearance = .system,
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
        retainsSignedPackages: Bool = false,
        librarySort: LibrarySort = .added,
        enforcesDownloadLimit: Bool = true,
        expiryRecheckOnActive: Bool = true,
        signingMode: SigningBackendSelection = .automatic,
        allowSigningFallback: Bool = true,
        activeSigningPresetID: UUID? = nil,
        signingPresets: [SigningPreset] = [],
        signingIdentityReferencesByBundleIdentifier: [String: String] = [:],
        automaticallySignPackages: Bool = false,
        useNovaDNSDynamic: Bool = false
    ) {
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
        self.librarySort = librarySort
        self.enforcesDownloadLimit = enforcesDownloadLimit
        self.expiryRecheckOnActive = expiryRecheckOnActive
        self.signingMode = signingMode
        self.allowSigningFallback = allowSigningFallback
        self.activeSigningPresetID = activeSigningPresetID
        self.signingPresets = signingPresets
        self.signingIdentityReferencesByBundleIdentifier =
            Self.validatedSigningIdentityReferences(signingIdentityReferencesByBundleIdentifier)
        self.automaticallySignPackages = automaticallySignPackages
        self.useNovaDNSDynamic = useNovaDNSDynamic
    }

    public static let `default` = StoreConfiguration()
}

public extension StoreConfiguration {
    /// How the library list orders its rows.
    enum LibrarySort: String, Codable, CaseIterable, Sendable {
        case name
        case added
        case version
        case size

        public var displayName: String {
            switch self {
            case .name: return "Name"
            case .added: return "Date added"
            case .version: return "Version"
            case .size: return "Size"
            }
        }
    }
}

extension StoreConfiguration {
    /// Settings written before a field existed keep their old values:
    /// every key decodes leniently so a missing one falls back to the
    /// documented default instead of failing the whole file.
    private enum LenientKeys: String, CodingKey {
        case appearance, refreshPolicy, preferredChannel, identityPreference,
            allowsCellularDownloads, verifiesDownloads, refreshWarningDays,
            anisetteServerURL, accountRelayURL, loopbackAddress, loopbackPort,
            preferredPairingUDID, showsSourceNews, retainsSignedPackages,
            librarySort, enforcesDownloadLimit, expiryRecheckOnActive,
            signingMode, allowSigningFallback, activeSigningPresetID,
            signingPresets, signingIdentityReferencesByBundleIdentifier,
            automaticallySignPackages, useNovaDNSDynamic
    }

    private static func validatedSigningIdentityReferences(
        _ references: [String: String]
    ) -> [String: String] {
        guard references.count <= 500 else { return [:] }
        return references.compactMapValues { reference in
            let normalized = reference.lowercased()
            guard normalized.count == 64,
                normalized.utf8.allSatisfy({
                    (48...57).contains($0) || (97...102).contains($0)
                })
            else { return nil }
            return normalized
        }.filter { BundleIdentifierPolicy.isValid($0.key) }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: LenientKeys.self)
        let defaults = StoreConfiguration.default
        appearance =
            try container.decodeIfPresent(
                Appearance.self,
                forKey: .appearance)
            ?? defaults.appearance
        refreshPolicy =
            try container.decodeIfPresent(
                RefreshPolicy.self,
                forKey: .refreshPolicy)
            ?? defaults.refreshPolicy
        preferredChannel =
            try container.decodeIfPresent(
                InstallChannel.self,
                forKey: .preferredChannel)
            ?? defaults.preferredChannel
        identityPreference =
            try container.decodeIfPresent(
                IdentityPreference.self,
                forKey: .identityPreference)
            ?? defaults.identityPreference
        allowsCellularDownloads =
            try container.decodeIfPresent(
                Bool.self, forKey: .allowsCellularDownloads)
            ?? defaults.allowsCellularDownloads
        verifiesDownloads =
            try container.decodeIfPresent(
                Bool.self,
                forKey: .verifiesDownloads)
            ?? defaults.verifiesDownloads
        refreshWarningDays =
            try container.decodeIfPresent(
                Int.self,
                forKey: .refreshWarningDays)
            ?? defaults.refreshWarningDays
        anisetteServerURL =
            try container.decodeIfPresent(
                URL.self,
                forKey: .anisetteServerURL)
            ?? defaults.anisetteServerURL
        accountRelayURL =
            try container.decodeIfPresent(
                URL.self,
                forKey: .accountRelayURL)
            ?? defaults.accountRelayURL
        loopbackAddress =
            try container.decodeIfPresent(
                String.self,
                forKey: .loopbackAddress)
            ?? defaults.loopbackAddress
        loopbackPort =
            try container.decodeIfPresent(
                UInt16.self,
                forKey: .loopbackPort)
            ?? defaults.loopbackPort
        preferredPairingUDID =
            try container.decodeIfPresent(
                String.self,
                forKey: .preferredPairingUDID)
            ?? defaults.preferredPairingUDID
        showsSourceNews =
            try container.decodeIfPresent(
                Bool.self,
                forKey: .showsSourceNews)
            ?? defaults.showsSourceNews
        retainsSignedPackages =
            try container.decodeIfPresent(
                Bool.self,
                forKey: .retainsSignedPackages)
            ?? defaults.retainsSignedPackages
        librarySort =
            try container.decodeIfPresent(
                LibrarySort.self,
                forKey: .librarySort)
            ?? defaults.librarySort
        enforcesDownloadLimit =
            try container.decodeIfPresent(
                Bool.self,
                forKey: .enforcesDownloadLimit)
            ?? defaults.enforcesDownloadLimit
        expiryRecheckOnActive =
            try container.decodeIfPresent(
                Bool.self,
                forKey: .expiryRecheckOnActive)
            ?? defaults.expiryRecheckOnActive
        let storedSigningMode = try? container.decode(
            String.self, forKey: .signingMode)
        signingMode =
            storedSigningMode
            .flatMap(SigningBackendSelection.init(rawValue:))
            ?? defaults.signingMode
        allowSigningFallback =
            try container.decodeIfPresent(
                Bool.self,
                forKey: .allowSigningFallback)
            ?? defaults.allowSigningFallback
        activeSigningPresetID =
            (try? container.decode(
                UUID.self, forKey: .activeSigningPresetID))
            ?? defaults.activeSigningPresetID
        signingPresets =
            (try? container.decode(
                [SigningPreset].self, forKey: .signingPresets))
            ?? defaults.signingPresets
        signingIdentityReferencesByBundleIdentifier = Self.validatedSigningIdentityReferences(
            (try? container.decode(
                [String: String].self,
                forKey: .signingIdentityReferencesByBundleIdentifier)) ?? [:])
        automaticallySignPackages =
            try container.decodeIfPresent(
                Bool.self, forKey: .automaticallySignPackages)
            ?? defaults.automaticallySignPackages
        useNovaDNSDynamic =
            try container.decodeIfPresent(
                Bool.self, forKey: .useNovaDNSDynamic)
            ?? defaults.useNovaDNSDynamic
    }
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
            let base =
                FileManager.default.urls(
                    for: .applicationSupportDirectory,
                    in: .userDomainMask
                ).first
                ?? FileManager.default.temporaryDirectory
            self.fileURL =
                base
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
            try FileManager.default.createDirectory(
                at: directory,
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
