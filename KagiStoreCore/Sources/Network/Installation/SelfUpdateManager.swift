// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreDomain
import Signing

/// In-app self-updater that reads `Docs/app-repo.json`-shaped metadata and hands off an OTA install.
public struct SelfUpdateManager: Sendable {
    /// Decoded `app-repo.json` payload published by the release pipeline.
    public struct ReleaseFeed: Codable, Equatable, Sendable {
        public var repository: String
        public var owner: String
        public var version: String
        public var updatedAt: String?
        public var downloadURL: String
        public var releaseNotesURL: String?

        public init(repository: String,
                    owner: String,
                    version: String,
                    updatedAt: String? = nil,
                    downloadURL: String,
                    releaseNotesURL: String? = nil) {
            self.repository = repository
            self.owner = owner
            self.version = version
            self.updatedAt = updatedAt
            self.downloadURL = downloadURL
            self.releaseNotesURL = releaseNotesURL
        }
    }

    public struct UpdateStatus: Sendable, Equatable {
        public let installedVersion: String
        public let availableVersion: String
        public let downloadURL: URL
        public let releaseNotesURL: URL?
        public var isUpdateAvailable: Bool

        public var summary: String {
            isUpdateAvailable
                ? "Version \(availableVersion) is available. You have \(installedVersion)."
                : "KagiStore \(installedVersion) is up to date."
        }
    }

    public enum UpdateError: LocalizedError, Equatable {
        case malformedFeed
        case insecureDownloadURL
        case downloadFailed(Int)

        public var errorDescription: String? {
            switch self {
            case .malformedFeed: "The update feed is not a valid app repository file."
            case .insecureDownloadURL: "Update downloads must use HTTPS."
            case .downloadFailed(let status): "The update feed could not be downloaded (HTTP \(status))."
            }
        }
    }

    /// Feed locations tried in order: the bundled override first, then the published site copy.
    public static let defaultFeedURL =
        URL(string: "https://raw.githubusercontent.com/\(Bundle.main.bundleIdentifier ?? "kagistore")/main/docs/website/app-repo.json")

    private let transport: @Sendable (URLRequest) async throws -> (Data, URLResponse)
    private let installedVersion: String

    public init(
        installedVersion: String,
        transport: (@Sendable (URLRequest) async throws -> (Data, URLResponse))? = nil
    ) {
        self.installedVersion = installedVersion
        self.transport = transport ?? { request in try await URLSession.shared.data(for: request) }
    }

    /// Fetches and decodes a release feed.
    public func fetchFeed(url: URL,
                          headers: [String: String] = ["Accept": "application/json"]) async throws -> ReleaseFeed {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        let (data, response) = try await transport(request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw UpdateError.downloadFailed(http.statusCode)
        }
        guard let feed = try? JSONDecoder().decode(ReleaseFeed.self, from: data) else {
            throw UpdateError.malformedFeed
        }
        return feed
    }

    /// Compares the installed version against a decoded feed.
    public func status(for feed: ReleaseFeed) throws -> UpdateStatus {
        guard let download = URL(string: feed.downloadURL), download.scheme?.lowercased() == "https" else {
            throw UpdateError.insecureDownloadURL
        }
        let notes = feed.releaseNotesURL.flatMap { URL(string: $0) }
        let newer = PreSignValidator.compareVersions(installedVersion, isLessThan: feed.version)
        return UpdateStatus(
            installedVersion: installedVersion,
            availableVersion: feed.version,
            downloadURL: download,
            releaseNotesURL: notes,
            isUpdateAvailable: newer
        )
    }

    /// Checks the default feed, returning nil when the bundle has no usable feed URL.
    public func checkDefaultFeed() async -> UpdateStatus? {
        guard let url = Self.defaultFeedURL else { return nil }
        guard let feed = try? await fetchFeed(url: url) else { return nil }
        return try? status(for: feed)
    }

    /// Builds the `itms-services` handoff iOS requires for in-place OTA updates.
    public nonisolated static func otaInstallURL(manifestURL: URL) -> URL? {
        guard manifestURL.scheme?.lowercased() == "https" else { return nil }
        var components = URLComponents()
        components.scheme = "itms-services"
        components.host = ""
        components.queryItems = [
            URLQueryItem(name: "action", value: "download-manifest"),
            URLQueryItem(name: "url", value: manifestURL.absoluteString)
        ]
        let encoded = components.percentEncodedQuery ?? ""
        return URL(string: "itms-services://?\(encoded)")
    }
}
