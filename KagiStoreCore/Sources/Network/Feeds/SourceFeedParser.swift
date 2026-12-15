// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import Storage

/// Decodes supported repository and release feeds into domain models.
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
        decryptionKey: Data? = nil,
        githubAssetPattern: String? = nil,
        githubBundleIdentifier: String? = nil
    ) throws -> ParsedSourceFeed {
        let normalizedURL = try normalizeSourceURL(sourceURL)
        let decodedData = try encryptedSourceDecoder.decode(data, key: decryptionKey)
        guard let json = JSON5FeedDecoder.object(from: decodedData) else {
            throw ParseError.invalidJSON
        }
        let sourceID = UUID()
        let feedObject = json as? [String: Any]
        let userInfo = feedObject?["userInfo"] as? [String: Any]
        let feedName = feedObject?["name"] as? String
            ?? userInfo?["name"] as? String
            ?? userInfo?["title"] as? String
        let name = [sourceName, feedName]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? inferredName(from: normalizedURL)
        let source = RepoSource(id: sourceID, name: name, url: normalizedURL)

        if let entries = json as? [[String: Any]] {
            if isGitHub(normalizedURL) {
                let apps = entries.compactMap {
                    appFromRelease(
                        $0,
                        sourceID: sourceID,
                        assetPattern: githubAssetPattern,
                        bundleIdentifier: githubBundleIdentifier
                    )
                }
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
            (object["apps"] as? [String: [String: Any]]).map { entries in
                entries.keys.sorted().compactMap { key in
                    guard var entry = entries[key] else { return nil }
                    if string(entry, keys: ["bundleIdentifier", "bundleID", "identifier"]) == nil {
                        entry["bundleIdentifier"] = key
                    }
                    return entry
                }
            } ?? []
        let rawNews = object["news"] as? [[String: Any]] ?? []
        guard object.keys.contains("apps")
                || object.keys.contains("applications")
                || object.keys.contains("news") else {
            if isGitHub(normalizedURL), let releases = object["releases"] as? [[String: Any]] {
                let apps = releases.compactMap {
                    appFromRelease(
                        $0,
                        sourceID: sourceID,
                        assetPattern: githubAssetPattern,
                        bundleIdentifier: githubBundleIdentifier
                    )
                }
                let news = releases.map { newsFromRelease($0, sourceID: sourceID, sourceName: name) }
                return ParsedSourceFeed(source: source, apps: apps, news: news)
            }
            throw ParseError.unsupportedFeed
        }
        let apps = rawApps.flatMap { appVariantsFromRepositoryEntry($0, sourceID: sourceID) }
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
            .map { entry in
                GroupedAppListing(
                    bundleIdentifier: entry.key,
                    apps: entry.value.sorted(by: packageVersionPrecedes)
                )
            }
            .sorted { $0.bundleIdentifier.localizedStandardCompare($1.bundleIdentifier) == .orderedAscending }
    }

    private func packageVersionPrecedes(_ lhs: AppPackage, _ rhs: AppPackage) -> Bool {
        let leftVersion = SemanticVersion(lhs.version)
        let rightVersion = SemanticVersion(rhs.version)
        if let leftVersion, let rightVersion, leftVersion != rightVersion {
            return leftVersion > rightVersion
        }
        if (leftVersion != nil) != (rightVersion != nil) {
            return leftVersion != nil
        }
        let leftSource = lhs.sourceID?.uuidString ?? ""
        let rightSource = rhs.sourceID?.uuidString ?? ""
        if leftSource != rightSource { return leftSource < rightSource }
        return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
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
}

extension SourceFeedParser {
    private func isGitHub(_ url: URL) -> Bool {
        url.host?.lowercased() == "api.github.com" || url.host?.lowercased() == "github.com"
    }

    private static func webURL(_ url: URL) -> URL? {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil else {
            return nil
        }
        return url
    }

    private static func patreonURL(_ url: URL) -> URL? {
        guard let normalized = webURL(url),
              normalized.scheme?.lowercased() == "https",
              let host = normalized.host?.lowercased(),
              host == "patreon.com" || host.hasSuffix(".patreon.com") else {
            return nil
        }
        return normalized
    }

    private func inferredName(from url: URL) -> String {
        let component = url.pathComponents.filter { $0 != "/" }.last
        return component?.replacingOccurrences(of: ".git", with: "") ?? url.host ?? "Repository"
    }

    private func appVariantsFromRepositoryEntry(
        _ entry: [String: Any],
        sourceID: UUID
    ) -> [AppPackage] {
        guard let versions = entry["versions"] as? [[String: Any]], !versions.isEmpty else {
            return appFromRepositoryEntry(entry, sourceID: sourceID).map { [$0] } ?? []
        }
        var base = entry
        base.removeValue(forKey: "versions")
        return versions.compactMap { version in
            var combined = base
            for (key, value) in version { combined[key] = value }
            return appFromRepositoryEntry(combined, sourceID: sourceID)
        }
    }

    private func appFromRepositoryEntry(_ entry: [String: Any], sourceID: UUID) -> AppPackage? {
        guard let name = string(entry, keys: ["name", "title"]),
              let bundle = string(entry, keys: ["bundleIdentifier", "bundleID", "identifier"]) else { return nil }
        let version = string(entry, keys: ["version", "versionString", "shortVersion"]) ?? "Unknown"
        let urlString = string(entry, keys: ["downloadURL", "downloadUrl", "download_url", "url"])
        let downloadURL = urlString.flatMap(URL.init(string:)).flatMap(Self.webURL)
        let iconURL = string(entry, keys: ["iconURL", "iconUrl", "icon_url", "icon"])
            .flatMap(URL.init(string:))
            .flatMap(Self.webURL)
        let developerURL = string(entry, keys: ["developerURL", "developerUrl", "website"])
            .flatMap(URL.init(string:))
            .flatMap(Self.webURL)
        let privacyURL = string(entry, keys: ["privacyURL", "privacyUrl", "privacyPolicyURL", "privacyPolicy"])
            .flatMap(URL.init(string:))
            .flatMap(Self.webURL)
        let appStoreURL = string(entry, keys: ["appStoreURL", "appStoreUrl", "storeURL"])
            .flatMap(URL.init(string:))
            .flatMap(Self.webURL)
        let capabilities = stringArray(entry["capabilities"] ?? entry["permissions"])
        return AppPackage(
            name: name,
            bundleIdentifier: bundle,
            version: version,
            buildNumber: string(entry, keys: ["buildNumber", "build_number", "CFBundleVersion", "build"]),
            downloadURL: downloadURL,
            iconURL: iconURL,
            sourceID: sourceID,
            subtitle: string(entry, keys: ["subtitle", "tagline"]),
            developerName: string(entry, keys: ["developerName", "developer", "author"]),
            developerURL: developerURL,
            appDescription: string(entry, keys: ["description", "localizedDescription", "summary"]),
            releaseNotes: string(entry, keys: ["releaseNotes", "release_notes", "versionDescription", "changelog"]),
            releaseDate: string(entry, keys: ["releaseDate", "versionDate", "publishedAt", "published_at"]).flatMap(parseDate),
            minimumOSVersion: string(entry, keys: ["minimumOSVersion", "minOSVersion", "minOS", "minimumOS"]),
            fileSizeBytes: integer(entry["sizeBytes"] ?? entry["fileSizeBytes"] ?? entry["size"]),
            screenshotURLs: urlArray(entry["screenshots"] ?? entry["screenshotURLs"]),
            capabilities: capabilities,
            privacyURL: privacyURL,
            appStoreID: string(entry, keys: ["appStoreID", "appStoreId", "appleID"]),
            appStoreURL: appStoreURL,
            sha256: string(entry, keys: ["sha256", "SHA256", "checksum"]),
            patreonURL: string(entry, keys: ["patreonURL", "patreonUrl", "patreon"])
                .flatMap(URL.init(string:))
                .flatMap(Self.patreonURL),
            requiresPatreon: bool(
                entry["requiresPatreon"] ?? entry["isPatreonRequired"] ?? entry["patreonRequired"]
                    ?? entry["patreonOnly"]
            ),
            isTweaked: entry["isTweaked"] as? Bool,
            isFreeAccountCompatible: entry["freeAccountCompatible"] as? Bool,
            rating: decimal(entry["rating"] ?? entry["userRating"] ?? entry["score"]),
            category: string(entry, keys: ["category", "genre"]),
            urlSchemes: stringArray(entry["urlSchemes"] ?? entry["URLSchemes"]),
            embeddedExtensionIdentifiers: stringArray(
                entry["embeddedExtensionIdentifiers"] ?? entry["extensions"]
            )
        )
    }

    private func appFromRelease(
        _ release: [String: Any],
        sourceID: UUID,
        assetPattern: String?,
        bundleIdentifier: String?
    ) -> AppPackage? {
        let assets = release["assets"] as? [[String: Any]] ?? []
        guard let asset = assets.first(where: { value in
            let filename = string(value, keys: ["name"]) ?? ""
            if let assetPattern { return GitHubAssetNameMatcher.matches(filename, pattern: assetPattern) }
            return filename.lowercased().hasSuffix(".ipa")
        }),
              let download = string(asset, keys: ["browser_download_url", "url"]),
              let downloadURL = URL(string: download).flatMap(Self.webURL) else { return nil }
        let title = string(release, keys: ["name", "tag_name"]) ?? inferredName(from: downloadURL)
        let version = string(release, keys: ["tag_name"]) ?? "Unknown"
        let slug = title.lowercased().replacingOccurrences(of: " ", with: "-")
        let bundle = bundleIdentifier ?? string(release, keys: ["bundleIdentifier", "bundle_id"]) ?? "github.\(slug)"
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
            buildNumber: string(release, keys: ["buildNumber", "build_number", "CFBundleVersion", "build"]),
            updateIdentifier: "release:\(string(release, keys: ["id"]) ?? version):asset:\(string(asset, keys: ["id"]) ?? download)",
            downloadURL: downloadURL,
            iconURL: iconURL,
            sourceID: sourceID,
            appDescription: string(release, keys: ["body"]),
            releaseNotes: string(release, keys: ["body"]),
            releaseDate: string(release, keys: ["published_at", "created_at"]).flatMap(parseDate),
            fileSizeBytes: integer(asset["size"])
        )
    }

    private func newsFromRelease(_ release: [String: Any], sourceID: UUID, sourceName: String) -> RepoNewsItem {
        let title = string(release, keys: ["name", "tag_name"]) ?? "Release"
        let id = string(release, keys: ["id"]) ?? title
        let appBundleIdentifier = string(release, keys: ["bundleIdentifier", "bundle_id"])
            ?? "github.\(title.lowercased().replacingOccurrences(of: " ", with: "-"))"
        let dateText = string(release, keys: ["published_at", "created_at"])
        let url = string(release, keys: ["html_url"]).flatMap(URL.init(string:)).flatMap(Self.webURL)
        let body = string(release, keys: ["body"])
        return RepoNewsItem(
            id: id,
            title: title,
            date: dateText.flatMap(parseDate),
            appBundleIdentifier: appBundleIdentifier,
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
        let bundles = stringArray(entry["appBundleIdentifiers"] ?? entry["appIDs"])
        let url = string(entry, keys: ["url", "link"]).flatMap(URL.init(string:)).flatMap(Self.webURL)
        let detail = string(entry, keys: ["caption", "description", "body"])
        return RepoNewsItem(
            id: id,
            title: title,
            date: dateText.flatMap(parseDate),
            appBundleIdentifier: bundle,
            appBundleIdentifiers: bundles,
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

    private func integer(_ value: Any?) -> Int64? {
        if let number = value as? NSNumber { return number.int64Value }
        if let value = value as? String { return Int64(value.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    private func decimal(_ value: Any?) -> Double? {
        if let number = value as? NSNumber { return number.doubleValue }
        if let value = value as? String { return Double(value.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    private func bool(_ value: Any?) -> Bool? {
        if let value = value as? Bool { return value }
        if let value = value as? NSNumber { return value.boolValue }
        guard let value = value as? String else { return nil }
        return switch value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "true", "yes", "1": true
        case "false", "no", "0": false
        default: nil
        }
    }

    private func stringArray(_ value: Any?) -> [String]? {
        if let values = value as? [String] { return values.filter { !$0.isEmpty } }
        if let values = value as? [[String: Any]] {
            return values.compactMap { string($0, keys: ["name", "title", "value", "url"]) }
        }
        if let values = value as? [String: Any] { return values.keys.sorted() }
        return nil
    }

    private func urlArray(_ value: Any?) -> [URL]? {
        let values: [String]
        if let strings = value as? [String] {
            values = strings
        } else if let dictionaries = value as? [[String: Any]] {
            values = dictionaries.compactMap { string($0, keys: ["url", "imageURL", "screenshotURL"]) }
        } else {
            return nil
        }
        let urls = values.compactMap(URL.init(string:)).compactMap(Self.webURL)
        return urls.isEmpty ? nil : urls
    }

    private func parseDate(_ value: String) -> Date? {
        ISO8601DateFormatter().date(from: value)
    }
}
