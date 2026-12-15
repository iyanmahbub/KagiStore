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
    /// Duration of the most recent successful feed request, in seconds.
    public var lastRefreshDuration: Double?
    public var isVerifiedOfficial: Bool?
    public var mirrorURL: URL?
    public var isUsingMirror: Bool?
    public var isHiddenFromDiscover: Bool?
    public var autoUpdateEnabled: Bool?
    public var sortIndex: Int?
    public var lastRefreshFailed: Bool?
    public var githubBundleIdentifier: String?
    public var githubAssetPattern: String?
    public var githubWorkflow: String?
    public var githubBranch: String?
    public var githubMarketingVersion: String?

    public init(
        id: UUID = UUID(),
        name: String,
        url: URL,
        isFavorite: Bool = false,
        lastRefreshedAt: Date = .distantPast,
        lastRefreshDuration: Double? = nil,
        isVerifiedOfficial: Bool? = nil,
        mirrorURL: URL? = nil,
        isUsingMirror: Bool? = nil,
        isHiddenFromDiscover: Bool? = nil,
        autoUpdateEnabled: Bool? = nil,
        sortIndex: Int? = nil,
        lastRefreshFailed: Bool? = nil,
        githubBundleIdentifier: String? = nil,
        githubAssetPattern: String? = nil,
        githubWorkflow: String? = nil,
        githubBranch: String? = nil,
        githubMarketingVersion: String? = nil
    ) {
        self.id = id
        self.name = name
        self.url = url
        self.isFavorite = isFavorite
        self.lastRefreshedAt = lastRefreshedAt
        self.lastRefreshDuration = lastRefreshDuration
        self.isVerifiedOfficial = isVerifiedOfficial
        self.mirrorURL = mirrorURL
        self.isUsingMirror = isUsingMirror
        self.isHiddenFromDiscover = isHiddenFromDiscover
        self.autoUpdateEnabled = autoUpdateEnabled
        self.sortIndex = sortIndex
        self.lastRefreshFailed = lastRefreshFailed
        self.githubBundleIdentifier = githubBundleIdentifier
        self.githubAssetPattern = githubAssetPattern
        self.githubWorkflow = githubWorkflow
        self.githubBranch = githubBranch
        self.githubMarketingVersion = githubMarketingVersion
    }
}

/// One cached catalog entry decoded from a repository feed.
@Model
public final class StoredDiscoverApp {
    @Attribute(.unique) public var id: UUID
    public var name: String
    public var bundleIdentifier: String
    public var version: String
    public var buildNumber: String?
    public var updateIdentifier: String?
    public var downloadURL: URL?
    public var iconURL: URL?
    public var sourceID: UUID
    public var subtitle: String?
    public var developerName: String?
    public var developerURL: URL?
    public var appDescription: String?
    public var releaseNotes: String?
    public var releaseDate: Date?
    public var minimumOSVersion: String?
    public var fileSizeBytes: Int64?
    public var screenshotURLs: [String]?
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
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        bundleIdentifier: String,
        version: String,
        downloadURL: URL?,
        buildNumber: String? = nil,
        updateIdentifier: String? = nil,
        iconURL: URL? = nil,
        sourceID: UUID,
        subtitle: String? = nil,
        developerName: String? = nil,
        developerURL: URL? = nil,
        appDescription: String? = nil,
        releaseNotes: String? = nil,
        releaseDate: Date? = nil,
        minimumOSVersion: String? = nil,
        fileSizeBytes: Int64? = nil,
        screenshotURLs: [String]? = nil,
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
        embeddedExtensionIdentifiers: [String]? = nil,
        updatedAt: Date = .now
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
    public var url: URL?
    public var appBundleIdentifier: String?
    public var appBundleIdentifiers: [String]?

    public init(
        id: String,
        title: String,
        date: Date?,
        sourceID: UUID,
        sourceName: String,
        detail: String?,
        url: URL? = nil,
        appBundleIdentifier: String? = nil,
        appBundleIdentifiers: [String]? = nil
    ) {
        self.id = id
        self.title = title
        self.date = date
        self.sourceID = sourceID
        self.sourceName = sourceName
        self.detail = detail
        self.url = url
        self.appBundleIdentifier = appBundleIdentifier
        self.appBundleIdentifiers = appBundleIdentifiers
    }
}

/// Installed, downloaded, or signed application tracked by the Library.
@Model
public final class StoredLibraryApp {
    @Attribute(.unique) public var id: UUID
    public var name: String
    public var bundleIdentifier: String
    public var version: String
    public var buildNumber: String?
    public var githubInstalledBuildIdentifier: String?
    public var pendingUpdateArchiveRelativePath: String?
    public var pendingUpdateVersion: String?
    public var pendingUpdateBuildNumber: String?
    public var pendingUpdateIdentifier: String?
    public var sourceID: UUID?
    /// Category bucket: `"downloaded"`, `"imported"`, or `"signed"`.
    public var originKind: String
    /// Legacy absolute URL fields remain for existing databases and non-container files.
    public var archiveURL: URL?
    public var originalArchiveURL: URL?
    /// Container-relative paths are canonical for imported archives and survive container UUID changes.
    public var archiveRelativePath: String?
    public var originalArchiveRelativePath: String?
    public var deactivatedDataArchiveURL: URL?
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
        buildNumber: String? = nil,
        githubInstalledBuildIdentifier: String? = nil,
        pendingUpdateArchiveRelativePath: String? = nil,
        pendingUpdateVersion: String? = nil,
        pendingUpdateBuildNumber: String? = nil,
        pendingUpdateIdentifier: String? = nil,
        originKind: String = "downloaded",
        archiveURL: URL? = nil,
        originalArchiveURL: URL? = nil,
        archiveRelativePath: String? = nil,
        originalArchiveRelativePath: String? = nil,
        deactivatedDataArchiveURL: URL? = nil,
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
        self.buildNumber = buildNumber
        self.githubInstalledBuildIdentifier = githubInstalledBuildIdentifier
        self.pendingUpdateArchiveRelativePath = pendingUpdateArchiveRelativePath
        self.pendingUpdateVersion = pendingUpdateVersion
        self.pendingUpdateBuildNumber = pendingUpdateBuildNumber
        self.pendingUpdateIdentifier = pendingUpdateIdentifier
        self.originKind = originKind
        self.archiveURL = archiveURL
        self.originalArchiveURL = originalArchiveURL
        self.archiveRelativePath = archiveRelativePath
            ?? archiveURL.flatMap { LibraryArchiveURLResolver.relativePath(for: $0) }
        self.originalArchiveRelativePath = originalArchiveRelativePath
            ?? originalArchiveURL.flatMap { LibraryArchiveURLResolver.relativePath(for: $0) }
        self.deactivatedDataArchiveURL = deactivatedDataArchiveURL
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
    public var appIDInventoryData: Data?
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
        appIDInventoryData: Data? = nil,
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
        self.appIDInventoryData = appIDInventoryData
        self.anisetteServerURL = anisetteServerURL
        self.updatedAt = updatedAt
    }
}

/// Creates the application's offline metadata store.
@MainActor
public final class PersistenceController {
    public static let storeFileName = "KagiStore.store"

    public let container: ModelContainer
    public let isInMemory: Bool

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
        let initialized = try Self.makeContainer(for: schema, inMemory: inMemory)
        container = initialized.container
        isInMemory = initialized.isInMemory
        Task {
            await DiagnosticLogger.shared.record(
                domain: .database,
                operation: "persistence-store",
                stage: "ready",
                severity: .info,
                humanSummary: "Local metadata store initialized.",
                state: ["inMemory": String(isInMemory)]
            )
        }
    }

    /// Fetches every model row of `type` from the main context.
    public func fetch<Model: PersistentModel>(_ type: Model.Type) throws -> [Model] {
        try container.mainContext.fetch(FetchDescriptor<Model>())
    }
}
