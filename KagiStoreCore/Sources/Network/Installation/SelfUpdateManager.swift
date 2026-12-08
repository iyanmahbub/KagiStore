// Copyright (c) KagiStore. All rights reserved.

import CryptoKit
import Foundation
import KagiStoreDomain
import Signing

private enum ReleaseFeedCodingKeys: String, CodingKey {
    case repository, repositoryURL, owner, developerName
    case version, updatedAt, date, downloadURL, releaseNotesURL, releaseNotes
    case sha256, size, channel, tag, manifestURL, bundleIdentifier, displayName
    case buildNumber, minimumOSVersion, architecture
}

/// In-app updater for the release metadata published with the app repository feed.
public struct SelfUpdateManager: Sendable {
    /// User-facing channel groups; beta includes release candidates and development includes nightly builds.
    public enum UpdateChannel: String, CaseIterable, Identifiable, Sendable {
        case stable
        case betaRC
        case nightlyDev

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .stable: "Stable"
            case .betaRC: "Beta / RC"
            case .nightlyDev: "Nightly / Dev"
            }
        }

        fileprivate var releaseChannels: Set<String> {
            switch self {
            case .stable: ["stable"]
            case .betaRC: ["beta", "rc"]
            case .nightlyDev: ["nightly", "dev"]
            }
        }
    }

    /// One version entry from the generated `app-repo.json` feed.
    public struct ReleaseFeed: Codable, Equatable, Sendable {
        public var repository: String
        public var owner: String
        public var version: String
        public var updatedAt: String?
        public var downloadURL: String
        public var releaseNotesURL: String?
        public var releaseNotes: String?
        public var sha256: String?
        public var size: Int64?
        public var channel: String?
        public var tag: String?
        public var manifestURL: String?
        public var bundleIdentifier: String?
        public var displayName: String?
        public var buildNumber: String?
        public var minimumOSVersion: String?
        public var architecture: String?

        public init(
            repository: String,
            owner: String,
            version: String,
            updatedAt: String? = nil,
            downloadURL: String,
            releaseNotesURL: String? = nil,
            releaseNotes: String? = nil,
            sha256: String? = nil,
            size: Int64? = nil,
            channel: String? = nil,
            tag: String? = nil,
            manifestURL: String? = nil,
            bundleIdentifier: String? = nil,
            displayName: String? = nil,
            buildNumber: String? = nil,
            minimumOSVersion: String? = nil,
            architecture: String? = nil
        ) {
            self.repository = repository
            self.owner = owner
            self.version = version
            self.updatedAt = updatedAt
            self.downloadURL = downloadURL
            self.releaseNotesURL = releaseNotesURL
            self.releaseNotes = releaseNotes
            self.sha256 = sha256
            self.size = size
            self.channel = channel
            self.tag = tag
            self.manifestURL = manifestURL
            self.bundleIdentifier = bundleIdentifier
            self.displayName = displayName
            self.buildNumber = buildNumber
            self.minimumOSVersion = minimumOSVersion
            self.architecture = architecture
        }

        public init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: ReleaseFeedCodingKeys.self)
            repository = try values.decodeIfPresent(String.self, forKey: .repository)
                ?? values.decodeIfPresent(String.self, forKey: .repositoryURL) ?? ""
            owner = try values.decodeIfPresent(String.self, forKey: .owner)
                ?? values.decodeIfPresent(String.self, forKey: .developerName) ?? ""
            version = try values.decode(String.self, forKey: .version)
            updatedAt = try values.decodeIfPresent(String.self, forKey: .updatedAt)
                ?? values.decodeIfPresent(String.self, forKey: .date)
            downloadURL = try values.decode(String.self, forKey: .downloadURL)
            releaseNotesURL = try values.decodeIfPresent(String.self, forKey: .releaseNotesURL)
            releaseNotes = try values.decodeIfPresent(String.self, forKey: .releaseNotes)
            sha256 = try values.decodeIfPresent(String.self, forKey: .sha256)
            size = try values.decodeIfPresent(Int64.self, forKey: .size)
            channel = try values.decodeIfPresent(String.self, forKey: .channel)
            tag = try values.decodeIfPresent(String.self, forKey: .tag)
            manifestURL = try values.decodeIfPresent(String.self, forKey: .manifestURL)
            bundleIdentifier = try values.decodeIfPresent(String.self, forKey: .bundleIdentifier)
            displayName = try values.decodeIfPresent(String.self, forKey: .displayName)
            buildNumber = try values.decodeIfPresent(String.self, forKey: .buildNumber)
            minimumOSVersion = try values.decodeIfPresent(String.self, forKey: .minimumOSVersion)
            architecture = try values.decodeIfPresent(String.self, forKey: .architecture)
        }

        public func encode(to encoder: Encoder) throws {
            var values = encoder.container(keyedBy: ReleaseFeedCodingKeys.self)
            try values.encode(repository, forKey: .repository)
            try values.encode(owner, forKey: .owner)
            try values.encode(version, forKey: .version)
            try values.encodeIfPresent(updatedAt, forKey: .updatedAt)
            try values.encode(downloadURL, forKey: .downloadURL)
            try values.encodeIfPresent(releaseNotesURL, forKey: .releaseNotesURL)
            try values.encodeIfPresent(releaseNotes, forKey: .releaseNotes)
            try values.encodeIfPresent(sha256, forKey: .sha256)
            try values.encodeIfPresent(size, forKey: .size)
            try values.encodeIfPresent(channel, forKey: .channel)
            try values.encodeIfPresent(tag, forKey: .tag)
            try values.encodeIfPresent(manifestURL, forKey: .manifestURL)
            try values.encodeIfPresent(bundleIdentifier, forKey: .bundleIdentifier)
            try values.encodeIfPresent(displayName, forKey: .displayName)
            try values.encodeIfPresent(buildNumber, forKey: .buildNumber)
            try values.encodeIfPresent(minimumOSVersion, forKey: .minimumOSVersion)
            try values.encodeIfPresent(architecture, forKey: .architecture)
        }
    }

    public struct UpdateStatus: Sendable, Equatable {
        public let installedVersion: String
        public let availableVersion: String
        public let downloadURL: URL
        public let manifestURL: URL?
        public let releaseNotesURL: URL?
        public let sha256: String
        public let size: Int64?
        public let channel: String
        public let isUpdateAvailable: Bool

        public var summary: String {
            isUpdateAvailable
                ? "Version \(availableVersion) is available. You have \(installedVersion)."
                : "KagiStore \(installedVersion) is up to date."
        }
    }

    public enum UpdateError: LocalizedError, Equatable {
        case malformedFeed
        case insecureDownloadURL
        case insecureManifestURL
        case missingChecksum
        case invalidChecksum
        case checksumMismatch(expected: String, actual: String)
        case sizeMismatch(expected: Int64, actual: Int64)
        case downloadFailed(Int)

        public var errorDescription: String? {
            switch self {
            case .malformedFeed: "The update feed is not a valid app repository file."
            case .insecureDownloadURL: "Update downloads must use HTTPS."
            case .insecureManifestURL: "Update manifests must use HTTPS."
            case .missingChecksum: "The selected release does not include a SHA-256 checksum."
            case .invalidChecksum: "The selected release has an invalid SHA-256 checksum."
            case .checksumMismatch(let expected, let actual):
                "SHA-256 verification failed. Expected \(expected), received \(actual)."
            case .sizeMismatch(let expected, let actual):
                "The package size does not match the release feed (expected \(expected), received \(actual))."
            case .downloadFailed(let status): "The update package could not be downloaded (HTTP \(status))."
            }
        }
    }

    private struct AppRepositoryDocument: Decodable {
        var repositoryURL: String?
        var repository: String?
        var owner: String?
        var developerName: String?
        var apps: [AppRepositoryEntry]?
    }

    private struct AppRepositoryEntry: Decodable {
        var name: String?
        var developerName: String?
        var bundleIdentifier: String?
        var version: String?
        var buildNumber: String?
        var updatedAt: String?
        var date: String?
        var downloadURL: String?
        var releaseNotesURL: String?
        var releaseNotes: String?
        var sha256: String?
        var size: Int64?
        var channel: String?
        var versions: [ReleaseFeed]?
    }

    /// Reads the per-build feed URL injected from `Brand.xcconfig`.
    public static var defaultFeedURL: URL? {
        guard let rawURL = Bundle.main.object(forInfoDictionaryKey: "AppRepositoryFeedURL") as? String,
              let url = URL(string: rawURL), isHTTPS(url) else {
            return nil
        }
        return url
    }

    private let transport: @Sendable (URLRequest) async throws -> (Data, URLResponse)
    private let downloadTransport: @Sendable (URLRequest) async throws -> (URL, URLResponse)
    private let installedVersion: String
    private let installedBuildNumber: String
    private let installedBundleIdentifier: String?

    public init(
        installedVersion: String,
        installedBuildNumber: String = "0",
        installedBundleIdentifier: String? = nil,
        transport: (@Sendable (URLRequest) async throws -> (Data, URLResponse))? = nil,
        downloadTransport: (@Sendable (URLRequest) async throws -> (URL, URLResponse))? = nil
    ) {
        self.installedVersion = installedVersion
        self.installedBuildNumber = installedBuildNumber
        self.installedBundleIdentifier = installedBundleIdentifier ?? Bundle.main.bundleIdentifier
        self.transport = transport ?? { request in try await URLSession.shared.data(for: request) }
        self.downloadTransport = downloadTransport ?? { request in try await URLSession.shared.download(for: request) }
    }
}

extension SelfUpdateManager {
    /// Downloads and decodes all version entries in the generated app repository feed.
    public func fetchReleases(
        url: URL,
        headers: [String: String] = ["Accept": "application/json"]
    ) async throws -> [ReleaseFeed] {
        let data = try await fetchData(url: url, headers: headers)
        let decoder = JSONDecoder()
        if let document = try? decoder.decode(AppRepositoryDocument.self, from: data),
           let apps = document.apps, !apps.isEmpty {
            let releases = Self.feedEntries(from: document)
            guard !releases.isEmpty else { throw UpdateError.malformedFeed }
            return releases
        }
        if let release = try? decoder.decode(ReleaseFeed.self, from: data) {
            return [release]
        }
        throw UpdateError.malformedFeed
    }

    private static func feedEntries(from document: AppRepositoryDocument) -> [ReleaseFeed] {
        let repository = document.repositoryURL ?? document.repository ?? ""
        let owner = document.owner ?? document.developerName ?? ""
        return (document.apps ?? []).flatMap { app in
            releases(for: app, repository: repository, owner: owner)
        }
    }

    private static func releases(
        for app: AppRepositoryEntry,
        repository: String,
        owner: String
    ) -> [ReleaseFeed] {
        if let entries = app.versions, !entries.isEmpty {
            return entries.map { release in
                releaseWithDefaults(release, from: app, repository: repository, owner: owner)
            }
        }
        guard let version = app.version, let downloadURL = app.downloadURL else { return [] }
        return [ReleaseFeed(
            repository: repository,
            owner: app.developerName ?? owner,
            version: version,
            updatedAt: app.updatedAt ?? app.date,
            downloadURL: downloadURL,
            releaseNotesURL: app.releaseNotesURL,
            releaseNotes: app.releaseNotes,
            sha256: app.sha256,
            size: app.size,
            channel: app.channel ?? "stable",
            bundleIdentifier: app.bundleIdentifier,
            displayName: app.name,
            buildNumber: app.buildNumber
        )]
    }

    private static func releaseWithDefaults(
        _ release: ReleaseFeed,
        from app: AppRepositoryEntry,
        repository: String,
        owner: String
    ) -> ReleaseFeed {
        var release = release
        if release.repository.isEmpty { release.repository = repository }
        if release.owner.isEmpty { release.owner = app.developerName ?? owner }
        if release.bundleIdentifier == nil { release.bundleIdentifier = app.bundleIdentifier }
        if release.displayName == nil { release.displayName = app.name }
        if release.releaseNotes == nil { release.releaseNotes = app.releaseNotes }
        if release.releaseNotesURL == nil { release.releaseNotesURL = app.releaseNotesURL }
        return release
    }

    /// Compatibility helper that returns the newest decoded feed record.
    public func fetchFeed(url: URL,
                          headers: [String: String] = ["Accept": "application/json"]) async throws -> ReleaseFeed {
        guard let release = try await fetchReleases(url: url, headers: headers).first else {
            throw UpdateError.malformedFeed
        }
        return release
    }

    /// Picks the newest release whose published channel is in the selected user-facing group.
    public static func latestRelease(in releases: [ReleaseFeed], channel: UpdateChannel) -> ReleaseFeed? {
        releases
            .filter { channel.releaseChannels.contains(($0.channel ?? "stable").lowercased()) }
            .sorted { lhs, rhs in
                if lhs.version != rhs.version {
                    return PreSignValidator.compareVersions(rhs.version, isLessThan: lhs.version)
                }
                let leftBuild = Int(lhs.buildNumber ?? "0") ?? 0
                let rightBuild = Int(rhs.buildNumber ?? "0") ?? 0
                if leftBuild != rightBuild { return leftBuild > rightBuild }
                return (lhs.updatedAt ?? "") > (rhs.updatedAt ?? "")
            }
            .first
    }

    /// Validates package metadata and determines whether it is newer than this installation.
    public func status(for feed: ReleaseFeed) throws -> UpdateStatus {
        guard let download = URL(string: feed.downloadURL), Self.isHTTPS(download) else {
            throw UpdateError.insecureDownloadURL
        }
        guard let digest = feed.sha256?.lowercased(), !digest.isEmpty else {
            throw UpdateError.missingChecksum
        }
        guard Self.isSHA256(digest) else { throw UpdateError.invalidChecksum }
        let manifest: URL?
        if let manifestString = feed.manifestURL {
            guard let url = URL(string: manifestString), Self.isHTTPS(url) else {
                throw UpdateError.insecureManifestURL
            }
            manifest = url
        } else {
            manifest = nil
        }
        let notes = feed.releaseNotesURL.flatMap { URL(string: $0) }.flatMap { Self.isHTTPS($0) ? $0 : nil }
        let newerVersion = PreSignValidator.compareVersions(installedVersion, isLessThan: feed.version)
        let sameVersion = !PreSignValidator.compareVersions(installedVersion, isLessThan: feed.version)
            && !PreSignValidator.compareVersions(feed.version, isLessThan: installedVersion)
        let newerBuild = sameVersion
            && (Int(feed.buildNumber ?? "0") ?? 0) > (Int(installedBuildNumber) ?? 0)
        let channelSwitch = feed.bundleIdentifier.map { $0 != installedBundleIdentifier } ?? false
        return UpdateStatus(
            installedVersion: installedVersion,
            availableVersion: feed.version,
            downloadURL: download,
            manifestURL: manifest,
            releaseNotesURL: notes,
            sha256: digest,
            size: feed.size,
            channel: feed.channel ?? "stable",
            isUpdateAvailable: newerVersion || newerBuild || channelSwitch
        )
    }

    /// Downloads the IPA to a temporary file and verifies its size and SHA-256 before handoff.
    public func verifyDownload(for feed: ReleaseFeed) async throws -> String {
        let status = try status(for: feed)
        var request = URLRequest(
            url: status.downloadURL,
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: 300
        )
        request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
        let (fileURL, response) = try await downloadTransport(request)
        defer { try? FileManager.default.removeItem(at: fileURL) }
        guard let finalURL = response.url, Self.isHTTPS(finalURL) else {
            throw UpdateError.insecureDownloadURL
        }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw UpdateError.downloadFailed(http.statusCode)
        }
        let attributes = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        let actualSize = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        if let expectedSize = feed.size, expectedSize > 0, actualSize != expectedSize {
            throw UpdateError.sizeMismatch(expected: expectedSize, actual: actualSize)
        }
        let file = try FileHandle(forReadingFrom: fileURL)
        defer { try? file.close() }
        var hasher = SHA256()
        while let data = try file.read(upToCount: 1024 * 1024), !data.isEmpty {
            hasher.update(data: data)
        }
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        guard digest == status.sha256 else {
            throw UpdateError.checksumMismatch(expected: status.sha256, actual: digest)
        }
        return digest
    }

    /// Checks the configured feed and returns the newest release in the requested channel group.
    public func checkDefaultFeed(channel: UpdateChannel = .stable) async -> UpdateStatus? {
        guard let url = Self.defaultFeedURL,
              let releases = try? await fetchReleases(url: url),
              let release = Self.latestRelease(in: releases, channel: channel) else {
            return nil
        }
        return try? status(for: release)
    }

    /// Builds the `itms-services` handoff iOS requires for in-place OTA updates.
    public nonisolated static func otaInstallURL(manifestURL: URL) -> URL? {
        guard isHTTPS(manifestURL), var components = URLComponents(string: "itms-services://") else { return nil }
        components.queryItems = [
            URLQueryItem(name: "action", value: "download-manifest"),
            URLQueryItem(name: "url", value: manifestURL.absoluteString)
        ]
        return components.url
    }

    private func fetchData(url: URL, headers: [String: String]) async throws -> Data {
        guard Self.isHTTPS(url) else { throw UpdateError.insecureDownloadURL }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        let (data, response) = try await transport(request)
        guard let finalURL = response.url, Self.isHTTPS(finalURL) else {
            throw UpdateError.insecureDownloadURL
        }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw UpdateError.downloadFailed(http.statusCode)
        }
        return data
    }

    private static func isHTTPS(_ url: URL) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return false }
        return components.scheme?.lowercased() == "https"
            && components.host?.isEmpty == false
            && components.user == nil
            && components.password == nil
    }

    private static func isSHA256(_ value: String) -> Bool {
        let hexadecimalCharacters = CharacterSet(charactersIn: "0123456789abcdef")
        return value.count == 64 && value.unicodeScalars.allSatisfy(hexadecimalCharacters.contains)
    }
}
