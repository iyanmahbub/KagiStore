//
//  ReleaseFeedResolver.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Resolves apps that publish releases instead of a source feed.
///
/// Some maintainers do not run a feed at all — they publish GitHub-style
/// releases with attached IPA assets. `ReleaseFeedResolver` turns one of
/// those release lists into the same `AppVersion` structures the source
/// parser produces, so the rest of KagiStore cannot tell the difference.
public final class ReleaseFeedResolver: @unchecked Sendable {
    /// A single release as the hosting API describes it.
    public struct Release: Codable, Sendable {
        public struct Asset: Codable, Sendable {
            public let name: String
            public let url: URL
            public let size: Int64?

            private enum CodingKeys: String, CodingKey {
                case name, size
                case url = "browser_download_url"
            }

            public init(name: String, url: URL, size: Int64? = nil) {
                self.name = name
                self.url = url
                self.size = size
            }

            public init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                self.name = try container.decode(String.self, forKey: .name)
                let raw = try container.decode(String.self, forKey: .url)
                guard let url = URL(string: raw) else {
                    throw DecodingError.dataCorruptedError(
                        forKey: .url, in: container,
                        debugDescription: "Not a valid URL: \(raw)")
                }
                self.url = url
                self.size = try container.decodeIfPresent(Int64.self, forKey: .size)
            }
        }

        public let tagName: String
        public let name: String?
        public let body: String?
        public let publishedAt: Date?
        public let prerelease: Bool
        public let assets: [Asset]
        public let htmlURL: URL?

        private enum CodingKeys: String, CodingKey {
            case name, body, assets, prerelease
            case tagName = "tag_name"
            case publishedAt = "published_at"
            case htmlURL = "html_url"
        }

        public init(
            tagName: String, name: String? = nil, body: String? = nil,
            publishedAt: Date? = nil, prerelease: Bool = false,
            assets: [Asset] = [], htmlURL: URL? = nil
        ) {
            self.tagName = tagName
            self.name = name
            self.body = body
            self.publishedAt = publishedAt
            self.prerelease = prerelease
            self.assets = assets
            self.htmlURL = htmlURL
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.tagName = try container.decode(String.self, forKey: .tagName)
            self.name = try container.decodeIfPresent(String.self, forKey: .name)
            self.body = try container.decodeIfPresent(String.self, forKey: .body)
            self.prerelease = try container.decodeIfPresent(Bool.self, forKey: .prerelease) ?? false
            self.assets = try container.decodeIfPresent([Asset].self, forKey: .assets) ?? []
            self.htmlURL = try container.decodeIfPresent(URL.self, forKey: .htmlURL)
            // Dates arrive as ISO-8601 with a fractional-seconds variant.
            if let raw = try container.decodeIfPresent(String.self, forKey: .publishedAt) {
                let formatter = ISO8601DateFormatter()
                formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                self.publishedAt =
                    formatter.date(from: raw)
                    ?? {
                        formatter.formatOptions = [.withInternetDateTime]
                        return formatter.date(from: raw)
                    }()
            } else {
                self.publishedAt = nil
            }
        }
    }

    /// How the caller wants prereleases treated.
    public enum Track: String, Sendable {
        /// Only stable releases.
        case stable
        /// Only releases marked as prereleases (nightly/beta channels).
        case prerelease
        /// Everything, newest first.
        case all
    }

    private let http: HTTPClient
    private let log: StoreLog

    public init(http: HTTPClient = URLSessionHTTPClient(), log: StoreLog = .shared) {
        self.http = http
        self.log = log
    }

    /// Fetches a release list and converts it into app versions.
    ///
    /// - Parameters:
    ///   - feedURL: the JSON endpoint that lists releases.
    ///   - track: which channel to keep.
    ///   - packageFilter: picks the relevant assets; by default `.ipa`
    ///     files with a `.tipa` fallback.
    public func versions(
        from feedURL: URL, track: Track = .stable,
        packageFilter: @Sendable ([Release.Asset]) -> [Release.Asset] = { assets in
            assets.filter {
                $0.name.lowercased().hasSuffix(".ipa")
                    || $0.name.lowercased().hasSuffix(".tipa")
            }
        }
    ) async throws -> [AppVersion] {
        let data = try await http.get(feedURL)
        return try Self.versions(
            fromReleases: data, track: track,
            packageFilter: packageFilter)
    }

    /// Converts an already-fetched release list into app versions.
    ///
    /// The fetcher uses this directly when a repository's releases arrive
    /// through the source pipeline instead of `versions(from:)`.
    public static func versions(
        fromReleases data: Data, track: Track = .stable,
        packageFilter: @Sendable ([Release.Asset]) -> [Release.Asset] = { assets in
            assets.filter {
                $0.name.lowercased().hasSuffix(".ipa")
                    || $0.name.lowercased().hasSuffix(".tipa")
            }
        }
    ) throws -> [AppVersion] {
        let releases: [Release]
        do {
            releases = try JSONDecoder().decode([Release].self, from: data)
        } catch {
            throw StoreError.decodingFailed("Release list: \(error.localizedDescription)")
        }

        let kept = releases.filter { release in
            switch track {
            case .stable: return !release.prerelease
            case .prerelease: return release.prerelease
            case .all: return true
            }
        }

        return kept.compactMap { release -> AppVersion? in
            let assets = packageFilter(release.assets)
            guard !assets.isEmpty else { return nil }
            let links = assets.map { asset in
                AppDownloadLink(url: asset.url, size: asset.size, platform: .device)
            }
            return AppVersion(
                versionString: Self.normalize(tag: release.tagName),
                date: release.publishedAt,
                localizedDescription: release.body,
                links: links,
                channel: release.prerelease ? "prerelease" : nil)
        }
    }

    /// Builds a single-app source entry from a release feed.
    ///
    /// This is how apps without a feed still appear in Discover: the caller
    /// supplies the app's metadata and gets back a `StoreApp` whose versions
    /// come from the release list.
    public func app(
        from feedURL: URL, metadata: StoreAppMetadata,
        track: Track = .stable
    ) async throws -> StoreApp {
        let versions = try await versions(from: feedURL, track: track)
        return StoreApp(
            bundleIdentifier: metadata.bundleIdentifier,
            name: metadata.name,
            subtitle: metadata.subtitle,
            appDescription: metadata.description,
            developerName: metadata.developerName,
            iconURL: metadata.iconURL,
            category: metadata.category,
            versions: versions,
            websiteURL: metadata.websiteURL
        )
    }

    /// Metadata the caller already knows about a release-published app.
    public struct StoreAppMetadata: Sendable {
        public let bundleIdentifier: String
        public let name: String
        public let subtitle: String?
        public let description: String?
        public let developerName: String?
        public let iconURL: URL?
        public let category: AppCategory
        public let websiteURL: URL?

        public init(
            bundleIdentifier: String, name: String, subtitle: String? = nil,
            description: String? = nil, developerName: String? = nil,
            iconURL: URL? = nil, category: AppCategory = .other,
            websiteURL: URL? = nil
        ) {
            self.bundleIdentifier = bundleIdentifier
            self.name = name
            self.subtitle = subtitle
            self.description = description
            self.developerName = developerName
            self.iconURL = iconURL
            self.category = category
            self.websiteURL = websiteURL
        }
    }

    /// Strips a leading `v` from a tag so `v1.2.0` compares as `1.2.0`.
    static func normalize(tag: String) -> String {
        guard tag.first == "v", tag.dropFirst().first?.isNumber == true else {
            return tag
        }
        return String(tag.dropFirst())
    }
}
