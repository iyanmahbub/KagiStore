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
    /// Where the package came from: a source feed URL or a file import.
    public let origin: Origin
    /// Local path of the package inside the app container, when retained.
    public var packageURL: URL?
    public var status: Status
    public var importedAt: Date
    /// Expiry of the profile the app is currently signed with.
    public var profileExpiry: Date?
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
        origin: Origin, packageURL: URL? = nil,
        status: Status = .imported, importedAt: Date = Date(),
        profileExpiry: Date? = nil, signedWith: String? = nil,
        lastError: String? = nil
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.name = name
        self.versionString = versionString
        self.origin = origin
        self.packageURL = packageURL
        self.status = status
        self.importedAt = importedAt
        self.profileExpiry = profileExpiry
        self.signedWith = signedWith
        self.lastError = lastError
        self.updateAvailableVersion = nil
        self.skippedVersion = nil
        self.updatesIgnored = false
    }

    private enum CodingKeys: String, CodingKey {
        case bundleIdentifier, name, versionString, origin, packageURL, status,
            importedAt, profileExpiry, signedWith, lastError,
            updateAvailableVersion, skippedVersion, updatesIgnored
    }

    /// Reads entries saved before the update controls existed.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        bundleIdentifier = try container.decode(String.self, forKey: .bundleIdentifier)
        name = try container.decode(String.self, forKey: .name)
        versionString = try container.decode(String.self, forKey: .versionString)
        origin = try container.decode(Origin.self, forKey: .origin)
        packageURL = try container.decodeIfPresent(URL.self, forKey: .packageURL)
        status = try container.decodeIfPresent(Status.self, forKey: .status) ?? .imported
        importedAt = try container.decodeIfPresent(Date.self, forKey: .importedAt) ?? Date()
        profileExpiry = try container.decodeIfPresent(Date.self, forKey: .profileExpiry)
        signedWith = try container.decodeIfPresent(String.self, forKey: .signedWith)
        lastError = try container.decodeIfPresent(String.self, forKey: .lastError)
        updateAvailableVersion = try container.decodeIfPresent(
            String.self, forKey: .updateAvailableVersion)
        skippedVersion = try container.decodeIfPresent(
            String.self, forKey: .skippedVersion)
        updatesIgnored =
            try container.decodeIfPresent(
                Bool.self, forKey: .updatesIgnored) ?? false
    }

    /// Parsed installed version for update comparisons.
    public var parsedVersion: VersionNumber { VersionNumber(versionString) }

    /// Health of the entry's provisioning profile, if it has one.
    public var expiryHealth: ExpiryCalculator.Health? {
        profileExpiry.map { ExpiryCalculator.health(for: $0) }
    }

    /// Whether a refresh should run for this entry right now.
    public var needsRefresh: Bool {
        guard let profileExpiry else { return false }
        return ExpiryCalculator.shouldRefresh(expiry: profileExpiry)
    }

    /// Whether a newer build exists in the tracked update metadata,
    /// honoring the user's skip and mute decisions.
    public var hasUpdate: Bool {
        guard let updateAvailableVersion, !updatesIgnored else { return false }
        if let skippedVersion,
            VersionNumber(updateAvailableVersion)
                == VersionNumber(skippedVersion)
        {
            return false
        }
        return VersionNumber(updateAvailableVersion) > parsedVersion
    }
}
