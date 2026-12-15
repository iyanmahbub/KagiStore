// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// An application available from a source or stored locally.
public struct AppPackage: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var bundleIdentifier: String
    public var version: String
    public var buildNumber: String?
    /// Stable upstream identity such as a release asset or Actions run/artifact pair.
    public var updateIdentifier: String?
    public var downloadURL: URL?
    public var iconURL: URL?
    public var sourceID: UUID?
    public var subtitle: String?
    public var developerName: String?
    public var developerURL: URL?
    public var appDescription: String?
    public var releaseNotes: String?
    public var releaseDate: Date?
    public var minimumOSVersion: String?
    public var fileSizeBytes: Int64?
    public var screenshotURLs: [URL]?
    public var capabilities: [String]?
    public var privacyURL: URL?
    public var appStoreID: String?
    public var appStoreURL: URL?
    public var sha256: String?
    public var patreonURL: URL?
    public var requiresPatreon: Bool?
    public var isTweaked: Bool?
    public var isFreeAccountCompatible: Bool?
    public var rating: Double?
    public var category: String?
    public var urlSchemes: [String]?
    public var embeddedExtensionIdentifiers: [String]?

    /// Exact release identity used when skipping a version/build pair.
    public var updateIdentity: String {
        if let updateIdentifier, !updateIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return updateIdentifier
        }
        guard let buildNumber, !buildNumber.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return version
        }
        return "\(version) (build \(buildNumber))"
    }

    public init(
        id: UUID = UUID(),
        name: String,
        bundleIdentifier: String,
        version: String,
        buildNumber: String? = nil,
        updateIdentifier: String? = nil,
        downloadURL: URL? = nil,
        iconURL: URL? = nil,
        sourceID: UUID? = nil,
        subtitle: String? = nil,
        developerName: String? = nil,
        developerURL: URL? = nil,
        appDescription: String? = nil,
        releaseNotes: String? = nil,
        releaseDate: Date? = nil,
        minimumOSVersion: String? = nil,
        fileSizeBytes: Int64? = nil,
        screenshotURLs: [URL]? = nil,
        capabilities: [String]? = nil,
        privacyURL: URL? = nil,
        appStoreID: String? = nil,
        appStoreURL: URL? = nil,
        sha256: String? = nil,
        patreonURL: URL? = nil,
        requiresPatreon: Bool? = nil,
        isTweaked: Bool? = nil,
        isFreeAccountCompatible: Bool? = nil,
        rating: Double? = nil,
        category: String? = nil,
        urlSchemes: [String]? = nil,
        embeddedExtensionIdentifiers: [String]? = nil
    ) {
        self.id = id
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.version = version
        self.buildNumber = buildNumber
        self.updateIdentifier = updateIdentifier
        self.downloadURL = downloadURL
        self.iconURL = iconURL
        self.sourceID = sourceID
        self.subtitle = subtitle
        self.developerName = developerName
        self.developerURL = developerURL
        self.appDescription = appDescription
        self.releaseNotes = releaseNotes
        self.releaseDate = releaseDate
        self.minimumOSVersion = minimumOSVersion
        self.fileSizeBytes = fileSizeBytes
        self.screenshotURLs = screenshotURLs
        self.capabilities = capabilities
        self.privacyURL = privacyURL
        self.appStoreID = appStoreID
        self.appStoreURL = appStoreURL
        self.sha256 = sha256
        self.patreonURL = patreonURL
        self.requiresPatreon = requiresPatreon
        self.isTweaked = isTweaked
        self.isFreeAccountCompatible = isFreeAccountCompatible
        self.rating = rating
        self.category = category
        self.urlSchemes = urlSchemes
        self.embeddedExtensionIdentifiers = embeddedExtensionIdentifiers
    }
}

/// Public certificate metadata; private material belongs in the vault.
public struct CertificateAsset: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var expirationDate: Date?

    public init(id: UUID = UUID(), name: String, expirationDate: Date? = nil) {
        self.id = id
        self.name = name
        self.expirationDate = expirationDate
    }
}

/// Metadata for a locally imported tweak.
public struct TweakItem: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var fileURL: URL
    public var isEnabled: Bool

    public init(id: UUID = UUID(), name: String, fileURL: URL, isEnabled: Bool = true) {
        self.id = id
        self.name = name
        self.fileURL = fileURL
        self.isEnabled = isEnabled
    }
}

/// A repository and its local display preferences.
public struct RepoSource: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var url: URL
    public var isFavorite: Bool

    public init(id: UUID = UUID(), name: String, url: URL, isFavorite: Bool = false) {
        self.id = id
        self.name = name
        self.url = url
        self.isFavorite = isFavorite
    }
}

/// Reusable signing options without secret material.
public struct SigningPreset: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var certificateID: UUID?
    public var randomizeBundleIdentifier: Bool

    public init(id: UUID = UUID(), name: String, certificateID: UUID? = nil, randomizeBundleIdentifier: Bool = false) {
        self.id = id
        self.name = name
        self.certificateID = certificateID
        self.randomizeBundleIdentifier = randomizeBundleIdentifier
    }
}

/// Signs a local application archive using a stored preset.
public protocol AppSigningProviding: Sendable {
    func sign(archive: URL, preset: SigningPreset) async throws -> URL
}

/// Installs a signed local application archive.
public protocol AppInstallingProviding: Sendable {
    func install(archive: URL) async throws
}

/// Injects selected tweaks into an application archive.
public protocol TweakInjecting: Sendable {
    func inject(_ tweaks: [TweakItem], into archive: URL) async throws -> URL
}

/// Controls an optional local transfer service.
public protocol TransferServerProviding: Sendable {
    func start() async throws -> URL
    func stop() async
}
