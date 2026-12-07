// Copyright (c) KagiStore. All rights reserved.

import CoreDomain
import Foundation
import SwiftData

@Model
final class StoredRepoSource {
    @Attribute(.unique) var id: UUID
    var name: String
    var url: URL
    var isFavorite: Bool
    init(id: UUID = UUID(), name: String, url: URL, isFavorite: Bool = false) {
        self.id = id; self.name = name; self.url = url; self.isFavorite = isFavorite
    }
}

@Model
final class StoredDiscoverApp {
    @Attribute(.unique) var id: UUID
    var name: String
    var bundleIdentifier: String
    var version: String
    var downloadURL: URL?
    var sourceID: UUID
    var updatedAt: Date
    init(id: UUID = UUID(), name: String, bundleIdentifier: String, version: String, downloadURL: URL?, sourceID: UUID, updatedAt: Date = .now) {
        self.id = id; self.name = name; self.bundleIdentifier = bundleIdentifier; self.version = version
        self.downloadURL = downloadURL; self.sourceID = sourceID; self.updatedAt = updatedAt
    }
}

@Model
final class StoredRepoNews {
    @Attribute(.unique) var id: String
    var title: String
    var date: Date?
    var sourceID: UUID
    var sourceName: String
    var detail: String?
    init(id: String, title: String, date: Date?, sourceID: UUID, sourceName: String, detail: String?) {
        self.id = id; self.title = title; self.date = date; self.sourceID = sourceID
        self.sourceName = sourceName; self.detail = detail
    }
}

@Model
final class StoredLibraryApp {
    @Attribute(.unique) var id: UUID
    var name: String
    var bundleIdentifier: String
    var version: String
    var sourceID: UUID?
    /// Category bucket: `"downloaded"`, `"imported"`, or `"signed"`.
    var originKind: String
    var archiveURL: URL?
    var originalArchiveURL: URL?
    var minimumOSVersion: String?
    var isFairPlayEncrypted: Bool
    var signedCertificateID: UUID?
    var signingIdentityName: String?
    var signedViaAppleID: Bool
    var signedAt: Date?
    var expirationDate: Date?
    var injectedTweakNames: [String]
    var customEntitlementsXML: String?
    var cloneSuffix: String?
    var addedAt: Date

    init(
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

@Model
final class StoredCertificate {
    @Attribute(.unique) var id: UUID
    var name: String
    var expirationDate: Date?
    var teamName: String?
    var teamIdentifier: String?
    var serialNumberHex: String?
    var distributionKindRaw: String
    var provisionsAllDevices: Bool
    var provisionedDevices: [String]
    var appGroups: [String]
    var entitlementKeys: [String]
    var entitlementsXML: String?
    /// `"valid"`, `"revoked"`, `"unknown"`, or `"checkFailed"`.
    var ocspStatusRaw: String
    var ocspRevokedDate: Date?
    var ocspRevocationReason: String?
    var lastOCSPCheckAt: Date?
    var importedAt: Date
    var isAppleIDGenerated: Bool

    init(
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

    var revocationStatus: RevocationStatus {
        switch ocspStatusRaw {
        case "valid": .valid
        case "revoked": .revoked(date: ocspRevokedDate, reason: ocspRevocationReason)
        case "checkFailed": .checkFailed
        default: .unknown
        }
    }

    func applyRevocationStatus(_ status: RevocationStatus, checkedAt: Date = .now) {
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

@Model
final class StoredAppleIDAccount {
    @Attribute(.unique) var id: UUID
    var appleIDEmail: String
    var teamIdentifier: String
    var teamName: String
    var certificateSerialNumber: String
    var expirationDate: Date
    var registeredAppIDCount: Int
    var maxWeeklyAppIDs: Int
    var anisetteServerURL: URL
    var updatedAt: Date

    init(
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

@Model
final class StoredTweak {
    @Attribute(.unique) var id: UUID
    var name: String
    var fileURL: URL
    var isEnabled: Bool
    var kindRaw: String
    var sizeBytes: Int64
    var architectures: [String]
    var dependencies: [String]
    var requiresSubstrateLoader: Bool
    var importedAt: Date

    init(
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

@Model
final class StoredSigningPreset {
    @Attribute(.unique) var id: UUID
    var name: String
    var certificateID: UUID?
    var randomizeBundleIdentifier: Bool
    init(id: UUID = UUID(), name: String, certificateID: UUID? = nil, randomizeBundleIdentifier: Bool = false) {
        self.id = id; self.name = name; self.certificateID = certificateID; self.randomizeBundleIdentifier = randomizeBundleIdentifier
    }
}

/// Creates the application's offline metadata store.
@MainActor
final class PersistenceController {
    let container: ModelContainer

    init(inMemory: Bool = false) throws {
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
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: inMemory)
        container = try ModelContainer(for: schema, configurations: [configuration])
    }
}

struct StorageMetrics: Sendable, Equatable {
    let cachedFileCount: Int
    let cacheBytes: Int64
}

/// Measures and removes disposable files from the application cache directory only.
enum StorageCleaner {
    static func metrics(fileManager: FileManager = .default) throws -> StorageMetrics {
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

    static func clearCache(fileManager: FileManager = .default) throws {
        guard let cache = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first else { return }
        for item in try fileManager.contentsOfDirectory(at: cache, includingPropertiesForKeys: nil) {
            try fileManager.removeItem(at: item)
        }
    }
}
