//
//  AlternateSourceParser.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Parses the simpler app-list dialects that feeds in the wild publish.
///
/// Not every feed uses the full manifest shape. Two simplified dialects are
/// common enough to support directly:
///
/// 1. **Plain array** — a top-level JSON array of app objects, each with a
///    name, version, and download URL.
/// 2. **Wrapped list** — an object with an `apps` array whose entries use
///    `download`/`url` for the package link instead of `versions[].links[]`.
///
/// Both are normalized into `StoreApp` so catalog code only ever sees one
/// shape. If a document parses as the canonical manifest, use
/// `SourceManifestParser` instead — this parser only claims documents the
/// canonical parser rejects.
public struct AlternateSourceParser: Sendable {
    public init() {}

    /// Attempts to interpret `data` as one of the alternate dialects.
    /// Returns `nil` when the document belongs to the canonical parser or is
    /// not recognizable at all.
    public func parse(_ data: Data, feedURL: URL) -> AppSource? {
        do {
            try SourceJSONDocumentSafety.validate(data)
        } catch {
            return nil
        }
        guard let root = try? JSONSerialization.jsonObject(with: data),
            let apps = extractApps(from: root)
        else {
            return nil
        }

        let storeApps = apps.compactMap { Self.storeApp(from: $0) }
        guard !storeApps.isEmpty else { return nil }

        var name = feedURL.host ?? "Source"
        var identifier: String?
        var description: String?
        var iconURL: URL?
        if let object = root as? [String: Any] {
            name = object["name"] as? String ?? name
            identifier = object["identifier"] as? String
            description = object["description"] as? String
            if let icon = object["iconURL"] as? String {
                iconURL = URL(string: icon)
            }
        }

        return AppSource(
            id: feedURL, name: name, identifier: identifier,
            sourceDescription: description, iconURL: iconURL,
            apps: storeApps, news: [])
    }

    /// True when the document looks like one of the supported dialects.
    public func canParse(_ data: Data) -> Bool {
        do {
            try SourceJSONDocumentSafety.validate(data)
        } catch {
            return false
        }
        guard let root = try? JSONSerialization.jsonObject(with: data) else { return false }
        if let array = root as? [[String: Any]] {
            return !array.isEmpty
        }
        if let object = root as? [String: Any],
            let apps = object["apps"] as? [[String: Any]]
        {
            return !apps.isEmpty && object["news"] == nil
        }
        return false
    }

    // MARK: - Dialect extraction

    private func extractApps(from root: Any) -> [[String: Any]]? {
        if let array = root as? [[String: Any]] {
            return array
        }
        if let object = root as? [String: Any],
            let apps = object["apps"] as? [[String: Any]]
        {
            return apps
        }
        return nil
    }

    private static func storeApp(from json: [String: Any]) -> StoreApp? {
        guard let name = json["name"] as? String else { return nil }

        // Identifier spellings across dialects, in order of preference.
        let identifier =
            (json["bundleIdentifier"] as? String)
            ?? (json["bundleID"] as? String)
            ?? (json["identifier"] as? String)
            ?? (json["bundle_id"] as? String)
        guard let identifier, !identifier.isEmpty else { return nil }

        let subtitle = json["subtitle"] as? String ?? json["tagline"] as? String
        let description = json["description"] as? String
        let developer =
            (json["developerName"] as? String)
            ?? (json["author"] as? String)
            ?? (json["developer"] as? String)
        let icon =
            (json["iconURL"] as? String).flatMap(URL.init(string:))
            ?? (json["icon"] as? String).flatMap(URL.init(string:))
        let rawScreenshots = json["screenshotURLs"] ?? json["screenshots"]
        let screenshotURLs: [URL]
        if let values = rawScreenshots as? [Any] {
            screenshotURLs = values.compactMap { value in
                if let string = value as? String { return URL(string: string) }
                guard let object = value as? [String: Any],
                    let string = (object["url"] as? String)
                        ?? (object["imageURL"] as? String)
                else { return nil }
                return URL(string: string)
            }
        } else {
            screenshotURLs = []
        }
        let category = AppCategory(normalizing: json["category"] as? String ?? "")
        let website = (json["websiteURL"] as? String).flatMap(URL.init(string:))

        // Version shapes: full `versions[]` objects, or a flat pair of
        // `version` + `download`/`url` fields on the app itself.
        var versions: [AppVersion] = []
        if let rawVersions = json["versions"] as? [[String: Any]] {
            versions = rawVersions.compactMap { versionJSON in
                guard let versionString = versionJSON["version"] as? String else { return nil }
                return makeVersion(versionJSON, versionString: versionString)
            }
        } else if let versionString = json["version"] as? String {
            let linkString =
                (json["download"] as? String)
                ?? (json["url"] as? String)
                ?? (json["ipa"] as? String)
            if let linkString, let linkURL = URL(string: linkString) {
                let size = (json["size"] as? Int64) ?? (json["size"] as? Int).map(Int64.init)
                let version = AppVersion(
                    versionString: versionString,
                    date: (json["date"] as? String).flatMap(parseDate),
                    localizedDescription: json["versionDescription"] as? String
                        ?? json["releaseNotes"] as? String,
                    links: [AppDownloadLink(url: linkURL, size: size)])
                versions = [version]
            }
        }

        guard !versions.isEmpty else { return nil }

        return StoreApp(
            bundleIdentifier: identifier, name: name,
            subtitle: subtitle, appDescription: description,
            developerName: developer, iconURL: icon,
            category: category, versions: versions,
            websiteURL: website)
    }

    private static func makeVersion(
        _ json: [String: Any],
        versionString: String
    ) -> AppVersion? {
        var links: [AppDownloadLink] = []
        if let rawLinks = json["links"] as? [[String: Any]] {
            for rawLink in rawLinks {
                guard let linkString = rawLink["url"] as? String,
                    let url = URL(string: linkString)
                else { continue }
                let size =
                    (rawLink["size"] as? Int64)
                    ?? (rawLink["size"] as? Int).map(Int64.init)
                links.append(AppDownloadLink(url: url, size: size))
            }
        } else if let linkString = (json["download"] as? String) ?? (json["url"] as? String),
            let url = URL(string: linkString)
        {
            let size = (json["size"] as? Int64) ?? (json["size"] as? Int).map(Int64.init)
            links.append(AppDownloadLink(url: url, size: size))
        }
        guard !links.isEmpty else { return nil }
        return AppVersion(
            versionString: versionString,
            date: (json["date"] as? String).flatMap(parseDate),
            localizedDescription: json["description"] as? String,
            links: links)
    }

    private static func parseDate(_ raw: String) -> Date? {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = iso.date(from: raw) { return date }
        iso.formatOptions = [.withInternetDateTime]
        if let date = iso.date(from: raw) { return date }
        let plain = DateFormatter()
        plain.dateFormat = "yyyy-MM-dd"
        plain.locale = Locale(identifier: "en_US_POSIX")
        return plain.date(from: raw)
    }
}
