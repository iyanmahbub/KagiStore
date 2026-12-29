//
//  RepositoryAggregator.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import CryptoKit
import Foundation

/// One app, as offered by one source.
///
/// Four feed dialects describe the same thing with different key names, so they
/// are normalised here into one value before anything merges them. Nothing is
/// invented: a field the feed did not provide stays `nil`, and a download URL
/// that is not absolute makes the offer unusable rather than silently relative.
public struct RepositoryApp: Sendable, Equatable, Hashable {
    public let bundleIdentifier: String
    public let name: String
    public let version: String
    public let buildVersion: String?
    public let minimumOSVersion: String?
    /// The newest OS the publisher says this build supports, when the feed says.
    /// An app built for iOS 14 still installs on iOS 17 and then misbehaves, so
    /// this is a warning the surfaces can state rather than a value to discard.
    public let maximumOSVersion: String?
    public let downloadURL: URL
    public let sizeBytes: Int?
    /// Lowercase SHA-256 the feed declared for the archive, when it declared one.
    public let declaredSHA256: String?
    public let iconURL: URL?
    public let screenshotURLs: [URL]
    /// Permission *keys* the app declares (`NSCameraUsageDescription`, …), which
    /// is what a preview can show without pretending to know entitlements.
    public let permissionKeys: [String]
    public let sourceURL: URL
    public let sourceName: String
    public let sourceDialect: RepositoryFeedNormalizer.Dialect

    public init(
        bundleIdentifier: String,
        name: String,
        version: String,
        buildVersion: String? = nil,
        minimumOSVersion: String? = nil,
        maximumOSVersion: String? = nil,
        downloadURL: URL,
        sizeBytes: Int? = nil,
        declaredSHA256: String? = nil,
        iconURL: URL? = nil,
        screenshotURLs: [URL] = [],
        permissionKeys: [String] = [],
        sourceURL: URL,
        sourceName: String,
        sourceDialect: RepositoryFeedNormalizer.Dialect
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.name = name
        self.version = version
        self.buildVersion = buildVersion
        self.minimumOSVersion = minimumOSVersion
        self.maximumOSVersion = maximumOSVersion
        self.downloadURL = downloadURL
        self.sizeBytes = sizeBytes
        self.declaredSHA256 = declaredSHA256
        self.iconURL = iconURL
        self.screenshotURLs = screenshotURLs
        self.permissionKeys = permissionKeys
        self.sourceURL = sourceURL
        self.sourceName = sourceName
        self.sourceDialect = sourceDialect
    }

    /// Whether the feed declared a hash at all. A feed without one is not
    /// "verified"; it is unverified, and the download path says so.
    public var hasDeclaredHash: Bool {
        declaredSHA256 != nil
    }
}

/// Reads AltStore-, ESign-, Scarlet- and plain-JSON feeds into `RepositoryApp`s.
///
/// The dialects differ only in where the app object keeps its identifier,
/// version and download link, so one tolerant reader serves all four and the
/// dialect it recognised is reported instead of guessed silently. A document
/// that matches none of them is refused with what it looked like.
public struct RepositoryFeedNormalizer: Sendable {
    public enum Dialect: String, Sendable, Equatable, CaseIterable {
        /// `apps[].versions[]` with `downloadURL` and `sha256`.
        case altStore
        /// `apps[]` with `versions[]` and store-style keys.
        case esign
        /// `apps[]` carrying the download link on the app itself.
        case scarlet
        /// A bare array of app objects.
        case plainJSON
    }

    public enum Failure: Error, LocalizedError, Equatable {
        case empty
        case notJSON(String)
        case noApps
        case tooLarge(Int)
        /// An eSign-style `source[...]` wrapper. The payload inside is a base64
        /// document XOR-encrypted with a key the publishing app ships, so this
        /// build says what it found instead of reporting a JSON syntax error.
        case encryptedEnvelope(EncryptedRepositoryEnvelope)

        public var errorDescription: String? {
            switch self {
            case .empty: return "The repository document is empty."
            case .notJSON(let detail): return "The repository is not valid JSON: \(detail)"
            case .noApps: return "The repository lists no apps this build can read."
            case .tooLarge(let limit):
                return "The repository document exceeds the \(limit)-byte limit."
            case .encryptedEnvelope(let envelope): return envelope.message
            }
        }
    }

    /// The largest feed this reader accepts.
    public static let maximumBytes = 16 * 1_024 * 1_024

    public init() {}

    /// Every app in the document, newest version of each app object.
    public func apps(in data: Data, feedURL: URL, sourceName: String) throws
        -> (apps: [RepositoryApp], dialect: Dialect)
    {
        guard !data.isEmpty else { throw Failure.empty }
        guard data.count <= Self.maximumBytes else { throw Failure.tooLarge(Self.maximumBytes) }
        // A wrapped body is its own diagnosis: every reference storefront that
        // reads these feeds carries the same key-derivation for them, and a
        // decoder that reports "not valid JSON" hides which document arrived.
        if let envelope = EncryptedRepositoryEnvelope.detect(in: data) {
            throw Failure.encryptedEnvelope(envelope)
        }
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw Failure.notJSON(error.localizedDescription)
        }
        let items: [Any]
        let dialect: Dialect
        if let array = object as? [Any] {
            items = array
            dialect = .plainJSON
        } else if let root = object as? [String: Any], let list = root["apps"] as? [Any] {
            items = list
            dialect = Self.dialect(of: list)
        } else {
            throw Failure.noApps
        }
        var apps: [RepositoryApp] = []
        for item in items {
            guard let dictionary = item as? [String: Any] else { continue }
            if let app = app(from: dictionary, feedURL: feedURL, sourceName: sourceName,
                             dialect: dialect)
            {
                apps.append(app)
            }
        }
        guard !apps.isEmpty else { throw Failure.noApps }
        return (apps, dialect)
    }

    static func dialect(of items: [Any]) -> Dialect {
        for case let dictionary as [String: Any] in items {
            if let versions = dictionary["versions"] as? [Any], !versions.isEmpty {
                let first = versions.compactMap { $0 as? [String: Any] }.first ?? [:]
                // ESign keeps the store identifiers next to the download link.
                if first["bundleVersion"] != nil || dictionary["store"] != nil {
                    return .esign
                }
                return .altStore
            }
            if dictionary["downloadURL"] != nil || dictionary["downloadURLs"] != nil {
                return .scarlet
            }
        }
        return .plainJSON
    }

    private func app(
        from dictionary: [String: Any], feedURL: URL, sourceName: String, dialect: Dialect
    ) -> RepositoryApp? {
        let bundleIdentifier =
            (dictionary["bundleIdentifier"] ?? dictionary["bundleID"] ?? dictionary["bundleId"])
            as? String
        guard let bundleIdentifier, !bundleIdentifier.isEmpty else { return nil }
        let name =
            (dictionary["name"] ?? dictionary["title"] ?? dictionary["appName"]) as? String
            ?? bundleIdentifier
        let versionObject =
            (dictionary["versions"] as? [Any])?.compactMap { $0 as? [String: Any] }.first
            ?? dictionary
        guard
            let version = (versionObject["version"] ?? versionObject["marketingVersion"])
                as? String,
            !version.isEmpty
        else { return nil }
        guard
            let urlText =
                (versionObject["downloadURL"] ?? versionObject["downloadUrl"]
                    ?? versionObject["url"] ?? dictionary["downloadURL"]) as? String,
            let downloadURL = URL(string: urlText), downloadURL.scheme?.hasPrefix("http") == true
        else { return nil }
        let declaredHash =
            ((versionObject["sha256"] ?? versionObject["sha256Hash"] ?? dictionary["sha256"])
                as? String)?.lowercased()
        let screenshots =
            ((versionObject["screenshotURLs"] ?? dictionary["screenshotURLs"]) as? [String] ?? [])
            .compactMap(URL.init(string:))
        // Two shapes carry the same idea: a flat `permissions` array of usage
        // keys, and AltSource's `appPermissions: [{ entitlements, privacy }]`
        // where the entitlement keys are the ones a preview should name.
        let flatPermissions =
            (dictionary["permissions"] ?? versionObject["permissions"]) as? [String] ?? []
        let declaredEntitlements =
            RepositoryApp.entitlementKeys(
                in: dictionary["appPermissions"] ?? versionObject["appPermissions"])
        let permissions = Set(flatPermissions).union(declaredEntitlements).sorted()
        return RepositoryApp(
            bundleIdentifier: bundleIdentifier,
            name: name,
            version: version,
            buildVersion: (versionObject["buildVersion"] ?? versionObject["bundleVersion"])
                as? String,
            minimumOSVersion: (versionObject["minOSVersion"] ?? versionObject["minimumOSVersion"])
                as? String,
            maximumOSVersion: (versionObject["maxOSVersion"] ?? versionObject["maximumOSVersion"]
                ?? dictionary["maxOSVersion"]) as? String,
            downloadURL: downloadURL,
            sizeBytes: (versionObject["size"] as? NSNumber)?.intValue
                ?? (versionObject["size"] as? Int),
            declaredSHA256: VerifiedArchiveHash.isWellFormed(declaredHash ?? "") ? declaredHash : nil,
            iconURL: ((dictionary["iconURL"] ?? dictionary["iconUrl"]) as? String)
                .flatMap(URL.init(string:)),
            screenshotURLs: screenshots,
            permissionKeys: permissions,
            sourceURL: feedURL,
            sourceName: sourceName,
            sourceDialect: dialect)
    }
}

/// The same app offered by several active sources.
public struct MergedApp: Sendable, Equatable {
    public let bundleIdentifier: String
    public let name: String
    /// Offers, best first: highest version, then a declared hash, then source name.
    public let offers: [RepositoryApp]

    public var sourceCount: Int { Set(offers.map(\.sourceURL)).count }

    /// `Available from 3 sources`, the row subtitle.
    public var availabilityText: String {
        sourceCount == 1 ? "Available from 1 source" : "Available from \(sourceCount) sources"
    }

    public var preferred: RepositoryApp? { offers.first }

    /// Chosen explicitly by the user when two sources offer the same version.
    public func offer(from sourceURL: URL) -> RepositoryApp? {
        offers.first { $0.sourceURL == sourceURL }
    }

    /// Screenshots across offers, de-duplicated, from the best offer first.
    public var screenshotURLs: [URL] {
        var seen = Set<URL>()
        return offers.flatMap(\.screenshotURLs).filter { seen.insert($0).inserted }
    }

    /// The union of the permission keys the offers declare.
    public var permissionKeys: [String] {
        Array(Set(offers.flatMap(\.permissionKeys))).sorted()
    }
}

/// Groups offers by bundle identifier.
public enum DuplicateAppMerger {
    public static func merge(_ apps: [RepositoryApp]) -> [MergedApp] {
        let grouped = Dictionary(grouping: apps, by: \.bundleIdentifier)
        return grouped.keys.sorted().compactMap { identifier in
            guard let offers = grouped[identifier], !offers.isEmpty else { return nil }
            let sorted = offers.sorted(by: preferred(_:_:))
            return MergedApp(
                bundleIdentifier: identifier, name: sorted[0].name, offers: sorted)
        }
        .sorted { lhs, rhs in
            lhs.name.caseInsensitiveCompare(rhs.name) == .orderedSame
                ? lhs.bundleIdentifier < rhs.bundleIdentifier
                : lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    /// Best offer first: newer version, then a declared hash, then source name so
    /// two callers with the same set always pick the same source.
    static func preferred(_ lhs: RepositoryApp, _ rhs: RepositoryApp) -> Bool {
        let order = compareVersions(lhs.version, rhs.version)
        if order != .orderedSame { return order == .orderedDescending }
        if lhs.hasDeclaredHash != rhs.hasDeclaredHash { return lhs.hasDeclaredHash }
        if lhs.sourceName != rhs.sourceName { return lhs.sourceName < rhs.sourceName }
        return lhs.downloadURL.absoluteString < rhs.downloadURL.absoluteString
    }

    /// Dotted numeric comparison: `1.10 > 1.9`, and a `-beta`/`+4` suffix does
    /// not change the ordering of the numeric part.
    public static func compareVersions(_ lhs: String, _ rhs: String) -> ComparisonResult {
        func parts(_ text: String) -> [Int] {
            text.split(whereSeparator: { $0 == "." || $0 == "-" || $0 == "+" })
                .map { Int($0.prefix(while: \.isNumber)) ?? 0 }
        }
        let left = parts(lhs)
        let right = parts(rhs)
        for index in 0..<max(left.count, right.count) {
            let a = index < left.count ? left[index] : 0
            let b = index < right.count ? right[index] : 0
            if a != b { return a > b ? .orderedDescending : .orderedAscending }
        }
        return .orderedSame
    }
}

/// A SHA-256 that has been checked against the bytes it describes.
///
/// The guard exists because the alternative is caching or signing whatever a
/// host returned: a feed's hash, the file's hash and the name on disk have to
/// agree before the archive is used. A feed that declares no hash cannot produce
/// this value at all, which is what keeps "unverified" from turning into
/// "verified by default".
public struct VerifiedArchiveHash: Sendable, Equatable, Hashable {
    public let sha256: String

    public enum Failure: Error, LocalizedError, Equatable {
        /// The feed declared no hash, so nothing could be compared.
        case notDeclared
        /// The declared hash is not 64 hex digits.
        case malformed(String)
        /// The bytes do not hash to the declared value.
        case mismatch(expected: String, actual: String)

        public var errorDescription: String? {
            switch self {
            case .notDeclared:
                return "This source does not publish a SHA-256, so the download cannot be verified."
            case .malformed(let value):
                return "The declared SHA-256 is not 64 hex digits: \(value)"
            case .mismatch(let expected, let actual):
                return "The archive's SHA-256 is \(actual), but the source declares \(expected)."
            }
        }
    }

    /// True for exactly 64 lowercase-or-uppercase hex digits.
    public static func isWellFormed(_ value: String) -> Bool {
        DownloadIntegrityPolicy.isSHA256(value)
    }

    public init?(_ value: String) {
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard Self.isWellFormed(normalized) else { return nil }
        self.sha256 = normalized
    }

    /// The lowercase hex SHA-256 of `data`.
    public static func digest(of data: Data) -> String {
        Data(CryptoKit.SHA256.hash(data: data)).map { String(format: "%02x", $0) }.joined()
    }

    /// Hashes `data` and compares it with what the feed declared.
    public static func verify(_ data: Data, declared: String?) throws -> VerifiedArchiveHash {
        guard let declared else { throw Failure.notDeclared }
        guard let expected = VerifiedArchiveHash(declared) else {
            throw Failure.malformed(declared)
        }
        let actual = Data(CryptoKit.SHA256.hash(data: data))
            .map { String(format: "%02x", $0) }
            .joined()
        guard actual == expected.sha256 else {
            throw Failure.mismatch(expected: expected.sha256, actual: actual)
        }
        return expected
    }
}
