// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// An application available from a source or stored locally.
public struct AppPackage: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var bundleIdentifier: String
    public var version: String
    public var downloadURL: URL?
    public var sourceID: UUID?

    public init(id: UUID = UUID(),
                                name: String,
                                bundleIdentifier: String,
                                version: String,
                                downloadURL: URL? = nil,
                                sourceID: UUID? = nil) {
        self.id = id
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.version = version
        self.downloadURL = downloadURL
        self.sourceID = sourceID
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
