//
//  LibraryEntry.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// A record of an app that lives in the local library.
///
/// Entries are created when an IPA is imported or an install completes, and
/// they carry everything the library needs to decide whether an update or a
/// refresh is due: the installed version, who signed it, and when the
/// provisioning profile behind it expires.
public struct LibraryEntry: Codable, Identifiable, Hashable, Sendable {
    /// Current lifecycle state of the entry.
    public enum Status: String, Codable, Sendable {
        /// Package imported and inspected, nothing signed yet.
        case imported
        /// A signing run is in progress.
        case signing
        /// Signed and ready to be handed to an install channel.
        case ready
        /// Handed to the device; waiting for the system to confirm.
        case installing
        /// Installed on the device.
        case installed
        /// Signing or installation failed; see `lastError`.
        case failed
    }

    public var id: String { bundleIdentifier }
    public let bundleIdentifier: String
    /// Display name and version, refreshed when a newer package is imported.
    public var name: String
    public var versionString: String
    /// Last version authoritatively observed as installed on the device.
    /// This remains separate from a newer imported or exported package.
    public var installedVersionString: String?
    /// User organization: favorite apps can be filtered and pinned first.
    public var isFavorite: Bool
    public var isPinned: Bool
    /// Where the package came from: a source feed URL or a file import.
    public var origin: Origin
    /// Stable feed/app/link attribution, separate from a potentially signed
    /// or expiring URL used to retrieve the package.
    public var sourceProvenance: SourceProvenance?

    public struct SourceProvenance: Codable, Hashable, Sendable {
        public let feedID: URL
        public let appRecordID: String
        public let version: String
        /// Stable identity derived from link metadata; never the retrieval URL.
        public let linkID: String

        public init(feedID: URL, appRecordID: String, version: String, linkID: String) {
            self.feedID = Self.safeFeedIdentity(feedID)
            self.appRecordID = appRecordID
            self.version = version
            self.linkID = linkID
        }

        private enum CodingKeys: String, CodingKey {
            case feedID, appRecordID, version, linkID
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.init(
                feedID: try container.decode(URL.self, forKey: .feedID),
                appRecordID: try container.decode(String.self, forKey: .appRecordID),
                version: try container.decode(String.self, forKey: .version),
                linkID: try container.decode(String.self, forKey: .linkID))
        }

        private static func safeFeedIdentity(_ url: URL) -> URL {
            // A parse/rebuild failure must not persist the original URL because
            // it may contain embedded credentials or a signed query token.
            LibraryEntry.stableFeedIdentity(for: url) ?? URL(string: "about:blank")!
        }
    }
    /// Persisted artifact history for imported, downloaded, replaced, and
    /// edited packages. LibraryStore bounds this list when appending records.
    public struct PackageLineage: Codable, Hashable, Sendable, Identifiable {
        public enum Operation: String, Codable, Hashable, Sendable {
            case imported
            case downloaded
            case replaced
            case edited
        }

        public let id: UUID
        public let operation: Operation
        public let packageSHA256: String
        public let parentSHA256: String?
        public let packageURL: URL?
        public let sourceProvenance: SourceProvenance?
        public let recordedAt: Date

        public init?(
            id: UUID = UUID(), operation: Operation, packageSHA256: String,
            parentSHA256: String? = nil, packageURL: URL? = nil,
            sourceProvenance: SourceProvenance? = nil, recordedAt: Date = Date()
        ) {
            guard let digest = Self.validDigest(packageSHA256),
                parentSHA256 == nil || Self.validDigest(parentSHA256 ?? "") != nil
            else { return nil }
            self.id = id
            self.operation = operation
            self.packageSHA256 = digest
            self.parentSHA256 = parentSHA256.flatMap(Self.validDigest)
            self.packageURL = packageURL
            self.sourceProvenance = sourceProvenance
            self.recordedAt = recordedAt
        }

        private enum CodingKeys: String, CodingKey {
            case id, operation, packageSHA256, parentSHA256, packageURL, sourceProvenance, recordedAt
        }

        public init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            let digest = try values.decode(String.self, forKey: .packageSHA256)
            let parent = try values.decodeIfPresent(String.self, forKey: .parentSHA256)
            guard let normalized = Self.validDigest(digest),
                parent == nil || Self.validDigest(parent ?? "") != nil
            else {
                throw DecodingError.dataCorruptedError(
                    forKey: .packageSHA256, in: values,
                    debugDescription: "Package lineage digests must be 64 hexadecimal characters.")
            }
            id = try values.decode(UUID.self, forKey: .id)
            operation = try values.decode(Operation.self, forKey: .operation)
            packageSHA256 = normalized
            parentSHA256 = parent.flatMap(Self.validDigest)
            packageURL = try values.decodeIfPresent(URL.self, forKey: .packageURL)
            sourceProvenance = try values.decodeIfPresent(SourceProvenance.self, forKey: .sourceProvenance)
            recordedAt = try values.decode(Date.self, forKey: .recordedAt)
        }

        private static func validDigest(_ value: String) -> String? {
            guard value.count == 64,
                value.unicodeScalars.allSatisfy({ CharacterSet(charactersIn: "0123456789abcdefABCDEF").contains($0) })
            else { return nil }
            return value.lowercased()
        }
    }

    public var packageLineage: [PackageLineage]

    /// Exact retained artifact facts captured only after a verified install.
    /// A version string alone is not sufficient to identify a build.
    public struct InstalledBuildProvenance: Codable, Hashable, Sendable {
        public let packageSHA256: String
        public let versionString: String
        public let buildVersion: String
        public let signedWith: String?
        public let deviceUDID: String?
        public let installedAt: Date

        public init?(
            packageSHA256: String, versionString: String, buildVersion: String,
            signedWith: String?, deviceUDID: String?, installedAt: Date = Date()
        ) {
            guard packageSHA256.count == 64,
                packageSHA256.unicodeScalars.allSatisfy({
                    CharacterSet(charactersIn: "0123456789abcdefABCDEF").contains($0)
                }),
                !versionString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                !buildVersion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                (deviceUDID?.count ?? 0) <= 256
            else { return nil }
            self.packageSHA256 = packageSHA256.lowercased()
            self.versionString = versionString
            self.buildVersion = buildVersion
            self.signedWith = signedWith
            self.deviceUDID = deviceUDID
            self.installedAt = installedAt
        }
    }

    public var installedBuildProvenance: InstalledBuildProvenance?

    /// Local path of the package inside the app container, when retained.
    public var packageURL: URL?
    /// True when the local IPA was intentionally offloaded to free storage.
    /// This is distinct from a package that was never imported or is missing.
    public var isOffloaded: Bool
    public var status: Status
    public var importedAt: Date
    /// Expiry of the profile the app is currently signed with.
    public var profileExpiry: Date?
    /// Expiry by embedded app/extension bundle identifier, retained separately.
    public struct ProfileExpiryRecord: Codable, Hashable, Sendable, Identifiable {
        public let bundleIdentifier: String
        public let expiresAt: Date
        public var id: String { bundleIdentifier }

        public init(bundleIdentifier: String, expiresAt: Date) {
            self.bundleIdentifier = bundleIdentifier
            self.expiresAt = expiresAt
        }
    }
    public var embeddedProfileExpiries: [ProfileExpiryRecord]
    /// Display name of the signing identity used, if any.
    public var signedWith: String?
    public var lastError: String?
    /// Bundle identifier of the source app this entry updates, when it is an
    /// update to something already tracked.
    public var updateAvailableVersion: String?
    /// Version the user chose to skip; that build stops counting as an
    /// update until it changes.
    public var skippedVersion: String?
    /// Update notifications muted for this entry; manual checks still work.
    public var updatesIgnored: Bool
    /// Preferred publisher for this app's updates. This ranks matching candidates first;
    /// it never authorizes a download, signing run, or installation by itself.
    public var preferredUpdateSourceURL: URL?

    /// Returns a stable, credential-free publisher identity suitable for persistence.
    /// Query strings and fragments are omitted because feeds may use expiring access tokens.
    public static func stableFeedIdentity(for url: URL) -> URL? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
            let scheme = components.scheme?.lowercased(),
            ["http", "https"].contains(scheme),
            let host = components.host?.lowercased(), !host.isEmpty
        else { return nil }
        components.scheme = scheme
        components.host = host
        components.user = nil
        components.password = nil
        components.query = nil
        components.fragment = nil
        return components.url
    }

    public enum Origin: Codable, Hashable, Sendable {
        /// Came from a source feed download.
        case source(URL)
        /// Imported from Files or a share handoff.
        case file
        /// Installed through a deep link or OTA handoff.
        case link
    }

    public init(
        bundleIdentifier: String, name: String, versionString: String,
        origin: Origin, packageURL: URL? = nil, isOffloaded: Bool = false,
        status: Status = .imported, importedAt: Date = Date(),
        installedVersionString: String? = nil,
        isFavorite: Bool = false, isPinned: Bool = false,
        profileExpiry: Date? = nil,
        embeddedProfileExpiries: [ProfileExpiryRecord] = [],
        signedWith: String? = nil,
        lastError: String? = nil,
        packageLineage: [PackageLineage] = [],
        installedBuildProvenance: InstalledBuildProvenance? = nil,
        preferredUpdateSourceURL: URL? = nil
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.name = name
        self.versionString = versionString
        self.installedVersionString =
            installedVersionString
            ?? (status == .installed ? versionString : nil)
        self.isFavorite = isFavorite
        self.isPinned = isPinned
        self.origin = origin
        self.sourceProvenance = nil
        self.packageLineage = packageLineage
        self.installedBuildProvenance = installedBuildProvenance
        self.packageURL = packageURL
        self.isOffloaded = isOffloaded && packageURL == nil
        self.status = status
        self.importedAt = importedAt
        self.profileExpiry = profileExpiry
        self.embeddedProfileExpiries = embeddedProfileExpiries
        self.signedWith = signedWith
        self.lastError = lastError
        self.updateAvailableVersion = nil
        self.skippedVersion = nil
        self.updatesIgnored = false
        self.preferredUpdateSourceURL = preferredUpdateSourceURL.flatMap(Self.stableFeedIdentity(for:))
    }

    private enum CodingKeys: String, CodingKey {
        case bundleIdentifier, name, versionString, installedVersionString,
            isFavorite, isPinned, origin, packageURL, isOffloaded, status, importedAt,
            profileExpiry, embeddedProfileExpiries, signedWith, lastError, updateAvailableVersion,
            skippedVersion, updatesIgnored, sourceProvenance, packageLineage,
            installedBuildProvenance, preferredUpdateSourceURL
    }

    /// Reads entries saved before the update controls existed.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        bundleIdentifier = try container.decode(String.self, forKey: .bundleIdentifier)
        name = try container.decode(String.self, forKey: .name)
        versionString = try container.decode(String.self, forKey: .versionString)
        isFavorite = try container.decodeIfPresent(Bool.self, forKey: .isFavorite) ?? false
        isPinned = try container.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
        origin = try container.decode(Origin.self, forKey: .origin)
        sourceProvenance = try container.decodeIfPresent(
            SourceProvenance.self, forKey: .sourceProvenance)
        packageLineage =
            try container.decodeIfPresent(
                [PackageLineage].self, forKey: .packageLineage) ?? []
        installedBuildProvenance = try container.decodeIfPresent(
            InstalledBuildProvenance.self, forKey: .installedBuildProvenance)
        packageURL = try container.decodeIfPresent(URL.self, forKey: .packageURL)
        isOffloaded =
            (try container.decodeIfPresent(Bool.self, forKey: .isOffloaded) ?? false)
            && packageURL == nil
        status = try container.decodeIfPresent(Status.self, forKey: .status) ?? .imported
        installedVersionString =
            try container.decodeIfPresent(
                String.self, forKey: .installedVersionString)
            ?? (status == .installed ? versionString : nil)
        importedAt = try container.decodeIfPresent(Date.self, forKey: .importedAt) ?? Date()
        profileExpiry = try container.decodeIfPresent(Date.self, forKey: .profileExpiry)
        embeddedProfileExpiries =
            try container.decodeIfPresent(
                [ProfileExpiryRecord].self, forKey: .embeddedProfileExpiries) ?? []
        signedWith = try container.decodeIfPresent(String.self, forKey: .signedWith)
        lastError = try container.decodeIfPresent(String.self, forKey: .lastError)
        updateAvailableVersion = try container.decodeIfPresent(
            String.self, forKey: .updateAvailableVersion)
        skippedVersion = try container.decodeIfPresent(
            String.self, forKey: .skippedVersion)
        updatesIgnored =
            try container.decodeIfPresent(
                Bool.self, forKey: .updatesIgnored) ?? false
        preferredUpdateSourceURL = try container.decodeIfPresent(
            URL.self, forKey: .preferredUpdateSourceURL
        )
        .flatMap(Self.stableFeedIdentity(for:))
    }

    /// Best locally available package version for update comparisons; if no
    /// package is retained, compare with the last device-confirmed version.
    public var parsedVersion: VersionNumber {
        VersionNumber(packageURL == nil ? (installedVersionString ?? versionString) : versionString)
    }

    /// Never offer a source release older than either the retained IPA or the
    /// latest device-reported version known for this bundle.
    public var updateComparisonVersion: VersionNumber {
        let packageVersion = parsedVersion
        guard let installedVersionString else { return packageVersion }
        let installedVersion = VersionNumber(installedVersionString)
        guard installedVersion.isValid else { return packageVersion }
        guard !packageVersion.isValid || installedVersion > packageVersion else {
            return packageVersion
        }
        return installedVersion
    }

    /// Whether KagiStore recorded a nonempty signing identity. This is not a
    /// verdict about an embedded signature in a publisher's package.
    public var hasRecordedSigningIdentity: Bool {
        signedWith?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    }

    /// A failed state or an explicit current failure message. Historical
    /// failures in other stores are not inferred from this entry.
    public var hasRecordedFailure: Bool {
        status == .failed || lastError?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    }

    /// Health of the entry's provisioning profile, if it has one.
    public var expiryHealth: ExpiryCalculator.Health? {
        profileExpiry.map { ExpiryCalculator.health(for: $0) }
    }

    /// Whether a refresh should run for this entry right now.
    public var needsRefresh: Bool { needsRefresh(at: Date()) }

    /// Date-injected variant for deterministic filtering and expiry tests.
    public func needsRefresh(at date: Date, calendar: Calendar = .current) -> Bool {
        guard let profileExpiry else { return false }
        return ExpiryCalculator.shouldRefresh(expiry: profileExpiry, now: date, calendar: calendar)
    }

    /// Whether a newer build exists in the tracked update metadata,
    /// honoring the user's skip and mute decisions.
    public var hasUpdate: Bool {
        guard let updateAvailableVersion, !updatesIgnored else { return false }
        let available = VersionNumber(updateAvailableVersion)
        let baseline = updateComparisonVersion
        guard available.isValid, baseline.isValid else { return false }
        if let skippedVersion, available == VersionNumber(skippedVersion) {
            return false
        }
        return available > baseline
    }
}
