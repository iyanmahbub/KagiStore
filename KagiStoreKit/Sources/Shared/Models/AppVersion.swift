//
//  AppVersion.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// One downloadable build of an app as a source feed publishes it.
public struct AppVersion: Codable, Hashable, Sendable {
    /// The display version, for example `2.4.1` or `1.10.0-beta.3`.
    public let versionString: String
    /// When this build was published, when the feed says so.
    public let date: Date?
    /// Release notes for this build, often Markdown or light HTML.
    public let localizedDescription: String?
    /// Where the package for this build can be fetched.
    public let links: [AppDownloadLink]
    /// The smallest OS version this build supports, when published.
    public let minOSVersion: String?
    /// The newest OS version the publisher says this build supports, when it says.
    /// Apple does not enforce this the way it enforces `minOSVersion`, so a feed
    /// that declares it is telling a person something a storefront should repeat.
    public let maxOSVersion: String?
    /// Optional release track, for example `beta` or `nightly`.
    /// Stable releases use `nil` so feeds without tracks keep their old identity.
    public let channel: String?

    public init(
        versionString: String, date: Date? = nil,
        localizedDescription: String? = nil,
        links: [AppDownloadLink], minOSVersion: String? = nil,
        maxOSVersion: String? = nil,
        channel: String? = nil
    ) {
        self.versionString = versionString
        self.date = date
        self.localizedDescription = localizedDescription
        self.links = links
        self.minOSVersion = minOSVersion
        self.maxOSVersion = maxOSVersion
        let normalizedChannel = channel?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.channel =
            normalizedChannel?.isEmpty == false && normalizedChannel != "stable"
            ? normalizedChannel
            : nil
    }

    /// Parsed form of `versionString` for comparisons.
    public var parsedVersion: VersionNumber { VersionNumber(versionString) }

    private enum CodingKeys: String, CodingKey {
        case versionString
        case version
        case date
        case versionDate
        case localizedDescription
        case versionDescription
        case links
        case minOSVersion
        case maxOSVersion
        case maximumOSVersion
        case channel
        case track
        case downloadURL
        case size
        case sha256
        case platform
    }

    /// Decodes KagiStore's canonical shape, flat `version` + `downloadURL`
    /// entries, and release-channel entries that pair a `track` with releases.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        let versionString =
            try container.decodeIfPresent(String.self, forKey: .versionString)
            ?? container.decodeIfPresent(String.self, forKey: .version)
            ?? ""
        self.versionString = versionString
        self.date =
            try container.decodeIfPresent(Date.self, forKey: .date)
            ?? container.decodeIfPresent(Date.self, forKey: .versionDate)
        self.localizedDescription =
            try container.decodeIfPresent(String.self, forKey: .localizedDescription)
            ?? container.decodeIfPresent(String.self, forKey: .versionDescription)
        self.minOSVersion = try container.decodeIfPresent(String.self, forKey: .minOSVersion)
        self.maxOSVersion =
            try container.decodeIfPresent(String.self, forKey: .maxOSVersion)
            ?? container.decodeIfPresent(String.self, forKey: .maximumOSVersion)
        let rawChannel =
            try container.decodeIfPresent(String.self, forKey: .channel)
            ?? container.decodeIfPresent(String.self, forKey: .track)
        let normalizedChannel = rawChannel?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.channel =
            normalizedChannel?.isEmpty == false && normalizedChannel != "stable"
            ? normalizedChannel
            : nil

        if let links = try container.decodeIfPresent([AppDownloadLink].self, forKey: .links),
            !links.isEmpty
        {
            self.links = links
        } else if let raw = try container.decodeIfPresent(String.self, forKey: .downloadURL),
            let url = URL(string: raw)
        {
            // Flat dialect: one implicit link.
            self.links = [
                AppDownloadLink(
                    url: url,
                    size: try container.decodeIfPresent(Int64.self, forKey: .size),
                    checksum: try container.decodeIfPresent(String.self, forKey: .sha256),
                    platform: try container.decodeIfPresent(String.self, forKey: .platform)
                        .flatMap(AppDownloadLink.Platform.init(rawValue:)) ?? .device)
            ]
        } else {
            self.links = []
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(versionString, forKey: .versionString)
        try container.encodeIfPresent(date, forKey: .date)
        try container.encodeIfPresent(localizedDescription, forKey: .localizedDescription)
        try container.encode(links, forKey: .links)
        try container.encodeIfPresent(minOSVersion, forKey: .minOSVersion)
        try container.encodeIfPresent(maxOSVersion, forKey: .maxOSVersion)
        try container.encodeIfPresent(channel, forKey: .channel)
    }

    /// The preferred link: a device build first, then the smallest download.
    public var preferredLink: AppDownloadLink? {
        let deviceLinks = links.filter { $0.platform == .device }
        let pool = deviceLinks.isEmpty ? links : deviceLinks
        return pool.min { $0.size ?? .max < $1.size ?? .max }
    }
}

/// A single download location for an [`AppVersion`](AppVersion).
public struct AppDownloadLink: Codable, Hashable, Sendable {
    public enum Platform: String, Codable, Sendable {
        /// Built for physical devices — what sideloading installs.
        case device
        /// Built for the simulator; never installable on device.
        case simulator
        /// A tweak or helper package rather than an app bundle.
        case tweak
    }

    public let url: URL
    /// Size in bytes when the feed publishes it.
    public let size: Int64?
    /// Lowercase hex SHA-256 of the package, when the feed publishes it.
    public let checksum: String?
    public let platform: Platform

    public init(
        url: URL, size: Int64? = nil, checksum: String? = nil,
        platform: Platform = .device
    ) {
        self.url = url
        self.size = size
        self.checksum = checksum
        self.platform = platform
    }

    private enum CodingKeys: String, CodingKey {
        case url, size, checksum, platform
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawURL = try container.decode(String.self, forKey: .url)
        guard let url = URL(string: rawURL) else {
            throw DecodingError.dataCorruptedError(
                forKey: .url, in: container,
                debugDescription: "Not a valid URL: \(rawURL)")
        }
        self.url = url
        self.size = try container.decodeIfPresent(Int64.self, forKey: .size)
        self.checksum = try container.decodeIfPresent(String.self, forKey: .checksum)
        // Feeds spell this field several ways; default to a device build.
        if let raw = try container.decodeIfPresent(String.self, forKey: .platform) {
            self.platform = Platform(rawValue: raw.lowercased()) ?? .device
        } else {
            self.platform = .device
        }
    }
}
