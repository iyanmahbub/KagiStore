// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import Storage

/// Decodes AltStore, ESign, and GitHub release feeds into domain models.
public struct SourceFeedParser: Sendable {
    public enum ParseError: LocalizedError {
        case invalidJSON
        case unsupportedFeed
        case invalidSourceURL

        public var errorDescription: String? {
            switch self {
            case .invalidJSON: "The repository response is not valid JSON."
            case .unsupportedFeed: "The JSON does not contain a supported repository feed."
            case .invalidSourceURL: "The repository URL is invalid."
            }
        }
    }

    private let encryptedSourceDecoder: EncryptedSourceDecoder

    public init(encryptedSourceDecoder: EncryptedSourceDecoder = EncryptedSourceDecoder()) {
        self.encryptedSourceDecoder = encryptedSourceDecoder
    }

    public func parse(
        _ data: Data,
        sourceURL: URL,
        sourceName: String? = nil,
        decryptionKey: Data? = nil
    ) throws -> ParsedSourceFeed {
        let normalizedURL = try normalizeSourceURL(sourceURL)
        let decodedData = try encryptedSourceDecoder.decode(data, key: decryptionKey)
        guard let json = try? JSONSerialization.jsonObject(with: decodedData, options: [.fragmentsAllowed]) else {
            throw ParseError.invalidJSON
        }
        let sourceID = UUID()
        let feedName = (json as? [String: Any])?["name"] as? String
        let name = [sourceName, feedName]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? inferredName(from: normalizedURL)
        let source = RepoSource(id: sourceID, name: name, url: normalizedURL)

        if let entries = json as? [[String: Any]] {
            if isGitHub(normalizedURL) {
                let apps = entries.compactMap { appFromRelease($0, sourceID: sourceID) }
                let news = entries.map { newsFromRelease($0, sourceID: sourceID, sourceName: name) }
                return ParsedSourceFeed(source: source, apps: apps, news: news)
            }
            let apps = entries.compactMap { appFromRepositoryEntry($0, sourceID: sourceID) }
            guard !apps.isEmpty else { throw ParseError.unsupportedFeed }
            return ParsedSourceFeed(source: source, apps: apps, news: [])
        }

        guard let object = json as? [String: Any] else { throw ParseError.unsupportedFeed }
        let rawApps = object["apps"] as? [[String: Any]] ??
            object["applications"] as? [[String: Any]] ??
            (object["apps"] as? [String: [String: Any]]).map { Array($0.values) } ?? []
        let rawNews = object["news"] as? [[String: Any]] ?? []
        guard object.keys.contains("apps")
                || object.keys.contains("applications")
                || object.keys.contains("news") else {
            if isGitHub(normalizedURL), let releases = object["releases"] as? [[String: Any]] {
                let apps = releases.compactMap { appFromRelease($0, sourceID: sourceID) }
                let news = releases.map { newsFromRelease($0, sourceID: sourceID, sourceName: name) }
                return ParsedSourceFeed(source: source, apps: apps, news: news)
            }
            throw ParseError.unsupportedFeed
        }
        let apps = rawApps.compactMap { appFromRepositoryEntry($0, sourceID: sourceID) }
        let news = rawNews.enumerated().map { index, entry in
            newsFromRepositoryEntry(entry, index: index, sourceID: sourceID, sourceName: name)
        }
        let permissions = permissionNames(object["permissions"])
        return ParsedSourceFeed(source: source, apps: apps, news: news, permissions: permissions)
    }

    /// Groups app entries case-insensitively without discarding source-specific versions.
    public func groupAppsByBundleID(_ apps: [AppPackage]) -> [GroupedAppListing] {
        Dictionary(grouping: apps) {
            $0.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
            .map { GroupedAppListing(bundleIdentifier: $0.key, apps: $0.value) }
            .sorted { $0.bundleIdentifier.localizedStandardCompare($1.bundleIdentifier) == .orderedAscending }
    }

    /// Accepts HTTP(S) URLs, bare hosts, and GitHub owner/repository identifiers.
    public func normalizeSourceURL(_ value: String) throws -> URL {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ParseError.invalidSourceURL }
        let repositoryPattern = #"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+(?:\.git)?$"#
        let candidate: String
        if trimmed.range(of: repositoryPattern, options: .regularExpression) != nil {
            candidate = "https://github.com/\(trimmed)"
        } else if trimmed.contains("://") {
            candidate = trimmed
        } else {
            candidate = "https://\(trimmed)"
        }
        guard let url = URL(string: candidate) else { throw ParseError.invalidSourceURL }
        return try normalizeSourceURL(url)
    }

    /// Normalizes scheme/host casing, removes fragments, and canonicalizes GitHub repository URLs.
    public func normalizeSourceURL(_ sourceURL: URL) throws -> URL {
        guard var components = URLComponents(url: sourceURL, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              let host = components.host?.lowercased(),
              !host.isEmpty,
              components.user == nil,
              components.password == nil else {
            throw ParseError.invalidSourceURL
        }
        components.scheme = scheme
        components.host = host
        components.fragment = nil
        if host == "github.com" {
            let path = components.path.split(separator: "/", omittingEmptySubsequences: true)
            if path.count >= 2 {
                let repository = String(path[1]).hasSuffix(".git")
                    ? String(path[1].dropLast(4))
                    : String(path[1])
                components.path = "/\(path[0])/\(repository)"
                components.query = nil
            }
        } else {
            while components.path.count > 1 && components.path.hasSuffix("/") {
                components.path.removeLast()
            }
        }
        guard let normalized = components.url else { throw ParseError.invalidSourceURL }
        return normalized
    }

    /// Converts an owner/repository URL into GitHub's releases API endpoint.
    public func githubReleasesURL(for sourceURL: URL) throws -> URL {
        let normalized = try normalizeSourceURL(sourceURL)
        let components = normalized.pathComponents.filter { $0 != "/" && !$0.isEmpty }
        guard normalized.host?.lowercased() == "github.com", components.count >= 2 else {
            throw ParseError.invalidSourceURL
        }
        return try githubReleasesURL(forRepository: "\(components[0])/\(components[1])")
    }

    /// Accepts a concise owner/repository identifier for a GitHub Releases source.
    public func githubReleasesURL(forRepository repository: String) throws -> URL {
        let components = repository.split(separator: "/", omittingEmptySubsequences: true)
        guard components.count == 2,
              components.allSatisfy({ $0.range(of: #"^[A-Za-z0-9_.-]+$"#, options: .regularExpression) != nil }) else {
            throw ParseError.invalidSourceURL
        }
        let rawRepository = String(components[1])
        let repo = rawRepository.hasSuffix(".git") ? String(rawRepository.dropLast(4)) : rawRepository
        guard let url = URL(string: "https://api.github.com/repos/\(components[0])/\(repo)/releases") else {
            throw ParseError.invalidSourceURL
        }
        return url
    }

    private func isGitHub(_ url: URL) -> Bool {
        url.host?.lowercased() == "api.github.com" || url.host?.lowercased() == "github.com"
    }

    private static func webURL(_ url: URL) -> URL? {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              let host = url.host, !host.isEmpty else {
            return nil
        }
        return url
    }

    private func inferredName(from url: URL) -> String {
        let component = url.pathComponents.filter { $0 != "/" }.last
        return component?.replacingOccurrences(of: ".git", with: "") ?? url.host ?? "Repository"
    }

    private func appFromRepositoryEntry(_ entry: [String: Any], sourceID: UUID) -> AppPackage? {
        guard let name = string(entry, keys: ["name", "title"]),
              let bundle = string(entry, keys: ["bundleIdentifier", "bundleID", "identifier"]) else { return nil }
        let version = string(entry, keys: ["version", "versionString", "shortVersion"]) ?? "Unknown"
        let urlString = string(entry, keys: ["downloadURL", "downloadUrl", "url"])
        let downloadURL = urlString.flatMap(URL.init(string:)).flatMap(Self.webURL)
        let iconURL = string(entry, keys: ["iconURL", "iconUrl", "icon_url", "icon"])
            .flatMap(URL.init(string:))
            .flatMap(Self.webURL)
        return AppPackage(
            name: name,
            bundleIdentifier: bundle,
            version: version,
            downloadURL: downloadURL,
            iconURL: iconURL,
            sourceID: sourceID
        )
    }

    private func appFromRelease(_ release: [String: Any], sourceID: UUID) -> AppPackage? {
        let assets = release["assets"] as? [[String: Any]] ?? []
        guard let asset = assets.first(where: {
            (string($0, keys: ["name"]) ?? "").lowercased().hasSuffix(".ipa")
        }) ?? assets.first,
              let download = string(asset, keys: ["browser_download_url", "url"]),
              let downloadURL = URL(string: download).flatMap(Self.webURL) else { return nil }
        let title = string(release, keys: ["name", "tag_name"]) ?? inferredName(from: downloadURL)
        let version = string(release, keys: ["tag_name"]) ?? "Unknown"
        let slug = title.lowercased().replacingOccurrences(of: " ", with: "-")
        let bundle = string(release, keys: ["bundleIdentifier", "bundle_id"]) ?? "github.\(slug)"
        let iconURL = assets.first(where: { asset in
            let name = (string(asset, keys: ["name"]) ?? "").lowercased()
            return [".png", ".jpg", ".jpeg", ".webp"].contains { name.hasSuffix($0) }
        })
        .flatMap { string($0, keys: ["browser_download_url", "url"]) }
        .flatMap(URL.init(string:))
        .flatMap(Self.webURL)
        return AppPackage(
            name: title,
            bundleIdentifier: bundle,
            version: version,
            downloadURL: downloadURL,
            iconURL: iconURL,
            sourceID: sourceID
        )
    }

    private func newsFromRelease(_ release: [String: Any], sourceID: UUID, sourceName: String) -> RepoNewsItem {
        let title = string(release, keys: ["name", "tag_name"]) ?? "Release"
        let id = string(release, keys: ["id"]) ?? title
        let dateText = string(release, keys: ["published_at", "created_at"])
        let url = string(release, keys: ["html_url"]).flatMap(URL.init(string:))
        let body = string(release, keys: ["body"])
        return RepoNewsItem(
            id: id,
            title: title,
            date: dateText.flatMap(parseDate),
            sourceID: sourceID,
            sourceName: sourceName,
            url: url,
            detail: body
        )
    }

    private func newsFromRepositoryEntry(
        _ entry: [String: Any],
        index: Int,
        sourceID: UUID,
        sourceName: String
    ) -> RepoNewsItem {
        let title = string(entry, keys: ["title", "name"]) ?? "Repository update"
        let id = string(entry, keys: ["id", "identifier"]) ?? "\(sourceID.uuidString)-\(index)"
        let dateText = string(entry, keys: ["date", "publishedAt", "published_at"])
        let bundle = string(entry, keys: ["appID", "bundleIdentifier", "bundleID"])
        let url = string(entry, keys: ["url", "link"]).flatMap(URL.init(string:))
        let detail = string(entry, keys: ["caption", "description", "body"])
        return RepoNewsItem(
            id: id,
            title: title,
            date: dateText.flatMap(parseDate),
            appBundleIdentifier: bundle,
            sourceID: sourceID,
            sourceName: sourceName,
            url: url,
            detail: detail
        )
    }

    private func permissionNames(_ value: Any?) -> [String] {
        if let values = value as? [String] { return values }
        if let values = value as? [[String: Any]] {
            return values.compactMap { string($0, keys: ["name", "identifier", "key"]) }
        }
        if let values = value as? [String: Any] { return values.keys.sorted() }
        return []
    }

    private func string(_ object: [String: Any], keys: [String]) -> String? {
        for key in keys {
            if let value = object[key] as? String, !value.isEmpty { return value }
            if let number = object[key] as? NSNumber { return number.stringValue }
        }
        return nil
    }

    private func parseDate(_ value: String) -> Date? {
        ISO8601DateFormatter().date(from: value)
    }
}
