// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import SwiftData

/// Cached repository source backing the Discover storefront.
@Model
public final class StoredRepoSource {
    @Attribute(.unique) public var id: UUID
    public var name: String
    public var url: URL
    public var isFavorite: Bool
    /// When a refresh last completed for this source; `.distantPast` until the first success.
    public var lastRefreshedAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        url: URL,
        isFavorite: Bool = false,
        lastRefreshedAt: Date = .distantPast
    ) {
        self.id = id
        self.name = name
        self.url = url
        self.isFavorite = isFavorite
        self.lastRefreshedAt = lastRefreshedAt
    }
}

/// One cached catalog entry decoded from a repository feed.
@Model
public final class StoredDiscoverApp {
    @Attribute(.unique) public var id: UUID
    public var name: String
    public var bundleIdentifier: String
    public var version: String
    public var downloadURL: URL?
    public var iconURL: URL?
    public var sourceID: UUID
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        bundleIdentifier: String,
        version: String,
        downloadURL: URL?,
        iconURL: URL? = nil,
        sourceID: UUID,
        updatedAt: Date = .now
    ) {
        self.id = id
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.version = version
        self.downloadURL = downloadURL
        self.iconURL = iconURL
        self.sourceID = sourceID
        self.updatedAt = updatedAt
    }
}

/// One cached release note published by a repository.
@Model
public final class StoredRepoNews {
    @Attribute(.unique) public var id: String
    public var title: String
    public var date: Date?
    public var sourceID: UUID
    public var sourceName: String
    public var detail: String?

    public init(id: String, title: String, date: Date?, sourceID: UUID, sourceName: String, detail: String?) {
        self.id = id
        self.title = title
        self.date = date
        self.sourceID = sourceID
        self.sourceName = sourceName
        self.detail = detail
    }
}

/// Installed, downloaded, or signed application tracked by the Library.
@Model
public final class StoredLibraryApp {
    @Attribute(.unique) public var id: UUID
    public var name: String
    public var bundleIdentifier: String
    public var version: String
    public var sourceID: UUID?
    /// Category bucket: `"downloaded"`, `"imported"`, or `"signed"`.
    public var originKind: String
    public var archiveURL: URL?
    public var originalArchiveURL: URL?
    public var minimumOSVersion: String?
    public var isFairPlayEncrypted: Bool
    public var signedCertificateID: UUID?
    public var signingIdentityName: String?
    public var signedViaAppleID: Bool
    public var signedAt: Date?
    public var expirationDate: Date?
    public var injectedTweakNames: [String]
    public var customEntitlementsXML: String?
    public var cloneSuffix: String?
    public var addedAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        bundleIdentifier: String,
        version: String,
        sourceID: UUID? = nil,
        originKind: String = "downloaded",
        archiveURL: URL? = nil,
        originalArchiveURL: URL? = nil,
        minimumOSVersion: String? = nil,
        isFairPlayEncrypted: Bool = false,
        signedCertificateID: UUID? = nil,
        signingIdentityName: String? = nil,
        signedViaAppleID: Bool = false,
        signedAt: Date? = nil,
        expirationDate: Date? = nil,
        injectedTweakNames: [String] = [],
        customEntitlementsXML: String? = nil,
        cloneSuffix: String? = nil,
        addedAt: Date = .now
    ) {
        self.id = id
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.version = version
        self.sourceID = sourceID
        self.originKind = originKind
        self.archiveURL = archiveURL
        self.originalArchiveURL = originalArchiveURL
        self.minimumOSVersion = minimumOSVersion
        self.isFairPlayEncrypted = isFairPlayEncrypted
        self.signedCertificateID = signedCertificateID
        self.signingIdentityName = signingIdentityName
        self.signedViaAppleID = signedViaAppleID
        self.signedAt = signedAt
        self.expirationDate = expirationDate
        self.injectedTweakNames = injectedTweakNames
        self.customEntitlementsXML = customEntitlementsXML
        self.cloneSuffix = cloneSuffix
        self.addedAt = addedAt
    }
}

/// Imported signing identity metadata; private key material lives in the Keychain Vault.
@Model
public final class StoredCertificate {
    @Attribute(.unique) public var id: UUID
    public var name: String
    public var expirationDate: Date?
    public var teamName: String?
    public var teamIdentifier: String?
    public var serialNumberHex: String?
    public var distributionKindRaw: String
    public var provisionsAllDevices: Bool
    public var provisionedDevices: [String]
    public var appGroups: [String]
    public var entitlementKeys: [String]
    public var entitlementsXML: String?
    /// `"valid"`, `"revoked"`, `"unknown"`, or `"checkFailed"`.
    public var ocspStatusRaw: String
    public var ocspRevokedDate: Date?
    public var ocspRevocationReason: String?
    public var lastOCSPCheckAt: Date?
    public var importedAt: Date
    public var isAppleIDGenerated: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        expirationDate: Date? = nil,
        teamName: String? = nil,
        teamIdentifier: String? = nil,
        serialNumberHex: String? = nil,
        distributionKindRaw: String = ProvisioningDistributionKind.development.rawValue,
        provisionsAllDevices: Bool = false,
        provisionedDevices: [String] = [],
        appGroups: [String] = [],
        entitlementKeys: [String] = [],
        entitlementsXML: String? = nil,
        ocspStatusRaw: String = "unknown",
        ocspRevokedDate: Date? = nil,
        ocspRevocationReason: String? = nil,
        lastOCSPCheckAt: Date? = nil,
        importedAt: Date = .now,
        isAppleIDGenerated: Bool = false
    ) {
        self.id = id
        self.name = name
        self.expirationDate = expirationDate
        self.teamName = teamName
        self.teamIdentifier = teamIdentifier
        self.serialNumberHex = serialNumberHex
        self.distributionKindRaw = distributionKindRaw
        self.provisionsAllDevices = provisionsAllDevices
        self.provisionedDevices = provisionedDevices
        self.appGroups = appGroups
        self.entitlementKeys = entitlementKeys
        self.entitlementsXML = entitlementsXML
        self.ocspStatusRaw = ocspStatusRaw
        self.ocspRevokedDate = ocspRevokedDate
        self.ocspRevocationReason = ocspRevocationReason
        self.lastOCSPCheckAt = lastOCSPCheckAt
        self.importedAt = importedAt
        self.isAppleIDGenerated = isAppleIDGenerated
    }

    public var revocationStatus: RevocationStatus {
        switch ocspStatusRaw {
        case "valid": .valid
        case "revoked": .revoked(date: ocspRevokedDate, reason: ocspRevocationReason)
        case "checkFailed": .checkFailed
        default: .unknown
        }
    }

    public func applyRevocationStatus(_ status: RevocationStatus, checkedAt: Date = .now) {
        lastOCSPCheckAt = checkedAt
        switch status {
        case .valid:
            ocspStatusRaw = "valid"
            ocspRevokedDate = nil
            ocspRevocationReason = nil
        case .revoked(let date, let reason):
            ocspStatusRaw = "revoked"
            ocspRevokedDate = date
            ocspRevocationReason = reason
        case .unknown:
            ocspStatusRaw = "unknown"
        case .checkFailed:
            ocspStatusRaw = "checkFailed"
        }
    }
}

/// Free Apple ID developer session metadata; secrets stay in the vault.
@Model
public final class StoredAppleIDAccount {
    @Attribute(.unique) public var id: UUID
    public var appleIDEmail: String
    public var teamIdentifier: String
    public var teamName: String
    public var certificateSerialNumber: String
    public var expirationDate: Date
    public var registeredAppIDCount: Int
    public var maxWeeklyAppIDs: Int
    public var anisetteServerURL: URL
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        appleIDEmail: String,
        teamIdentifier: String,
        teamName: String,
        certificateSerialNumber: String,
        expirationDate: Date,
        registeredAppIDCount: Int = 0,
        maxWeeklyAppIDs: Int = 10,
        anisetteServerURL: URL,
        updatedAt: Date = .now
    ) {
        self.id = id
        self.appleIDEmail = appleIDEmail
        self.teamIdentifier = teamIdentifier
        self.teamName = teamName
        self.certificateSerialNumber = certificateSerialNumber
        self.expirationDate = expirationDate
        self.registeredAppIDCount = registeredAppIDCount
        self.maxWeeklyAppIDs = maxWeeklyAppIDs
        self.anisetteServerURL = anisetteServerURL
        self.updatedAt = updatedAt
    }
}

/// Vault entry for one imported tweak artifact.
@Model
public final class StoredTweak {
    @Attribute(.unique) public var id: UUID
    public var name: String
    public var fileURL: URL
    public var isEnabled: Bool
    public var kindRaw: String
    public var sizeBytes: Int64
    public var architectures: [String]
    public var dependencies: [String]
    public var requiresSubstrateLoader: Bool
    public var importedAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        fileURL: URL,
        isEnabled: Bool = true,
        kindRaw: String? = nil,
        sizeBytes: Int64 = 0,
        architectures: [String] = [],
        dependencies: [String] = [],
        requiresSubstrateLoader: Bool = false,
        importedAt: Date = .now
    ) {
        self.id = id
        self.name = name
        self.fileURL = fileURL
        self.isEnabled = isEnabled
        self.kindRaw = kindRaw ?? fileURL.pathExtension.lowercased()
        self.sizeBytes = sizeBytes
        self.architectures = architectures
        self.dependencies = dependencies
        self.requiresSubstrateLoader = requiresSubstrateLoader
        self.importedAt = importedAt
    }
}

/// Reusable signing preset without secret material.
@Model
public final class StoredSigningPreset {
    @Attribute(.unique) public var id: UUID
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

/// Creates the application's offline metadata store.
@MainActor
public final class PersistenceController {
    public static let storeFileName = "KagiStore.store"

    public let container: ModelContainer

    public init(inMemory: Bool = false) throws {
        let schema = Schema([
            StoredRepoSource.self,
            StoredDiscoverApp.self,
            StoredRepoNews.self,
            StoredLibraryApp.self,
            StoredCertificate.self,
            StoredAppleIDAccount.self,
            StoredTweak.self,
            StoredSigningPreset.self
        ])
        if !inMemory {
            try Self.prepareApplicationSupportDirectory()
        }
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: inMemory)
        container = try ModelContainer(for: schema, configurations: [configuration])
    }

    private static func prepareApplicationSupportDirectory() throws {
        let fileManager = FileManager.default
        let appGroupIdentifier = Bundle.main.object(forInfoDictionaryKey: "AppGroupIdentifier") as? String
        let applicationSupportDirectory: URL
        if let appGroupIdentifier,
           let groupContainer = fileManager.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier) {
            applicationSupportDirectory = groupContainer
                .appendingPathComponent("Library", isDirectory: true)
                .appendingPathComponent("Application Support", isDirectory: true)
        } else {
            guard let directory = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
                return
            }
            applicationSupportDirectory = directory
        }
        try fileManager.createDirectory(at: applicationSupportDirectory, withIntermediateDirectories: true)
    }

    /// Fetches every model row of `type` from the main context.
    public func fetch<Model: PersistentModel>(_ type: Model.Type) throws -> [Model] {
        try container.mainContext.fetch(FetchDescriptor<Model>())
    }
}

/// Byte and file counts reported by the storage cleaner.
public struct StorageMetrics: Sendable, Equatable {
    public let cachedFileCount: Int
    public let cacheBytes: Int64

    public init(cachedFileCount: Int, cacheBytes: Int64) {
        self.cachedFileCount = cachedFileCount
        self.cacheBytes = cacheBytes
    }
}

/// Measures and removes disposable files from the application cache directory only.
public enum StorageCleaner {
    public static func metrics(fileManager: FileManager = .default) throws -> StorageMetrics {
        guard let cache = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first,
              fileManager.fileExists(atPath: cache.path) else {
            return StorageMetrics(cachedFileCount: 0, cacheBytes: 0)
        }
        guard let enumerator = fileManager.enumerator(
            at: cache,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return StorageMetrics(cachedFileCount: 0, cacheBytes: 0)
        }
        var fileCount = 0
        var totalBytes: Int64 = 0
        while let item = enumerator.nextObject() as? URL {
            let values = try item.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values.isRegularFile == true else { continue }
            fileCount += 1
            totalBytes += Int64(values.fileSize ?? 0)
        }
        return StorageMetrics(cachedFileCount: fileCount, cacheBytes: totalBytes)
    }

    public static func clearCache(fileManager: FileManager = .default) throws {
        guard let cache = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first else { return }
        for item in try fileManager.contentsOfDirectory(at: cache, includingPropertiesForKeys: nil) {
            try fileManager.removeItem(at: item)
        }
    }
}
