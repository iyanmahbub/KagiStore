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

    public init(
        versionString: String, date: Date? = nil,
        localizedDescription: String? = nil,
        links: [AppDownloadLink], minOSVersion: String? = nil
    ) {
        self.versionString = versionString
        self.date = date
        self.localizedDescription = localizedDescription
        self.links = links
        self.minOSVersion = minOSVersion
    }

    /// Parsed form of `versionString` for comparisons.
    public var parsedVersion: VersionNumber { VersionNumber(versionString) }

    private enum CodingKeys: String, CodingKey {
        case versionString
        case version
        case date
        case localizedDescription
        case links
        case minOSVersion
        case downloadURL
        case size
        case sha256
        case platform
    }

    /// Decodes both KagiStore's canonical shape and the flat dialect most
    /// feeds publish: `version` + `downloadURL` (+ `size`, `sha256`) with an
    /// optional `versions[]` history beside it.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        let versionString =
            try container.decodeIfPresent(String.self, forKey: .versionString)
            ?? container.decodeIfPresent(String.self, forKey: .version)
            ?? ""
        self.versionString = versionString
        self.date = try container.decodeIfPresent(Date.self, forKey: .date)
        self.localizedDescription = try container.decodeIfPresent(
            String.self, forKey: .localizedDescription)
        self.minOSVersion = try container.decodeIfPresent(String.self, forKey: .minOSVersion)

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
