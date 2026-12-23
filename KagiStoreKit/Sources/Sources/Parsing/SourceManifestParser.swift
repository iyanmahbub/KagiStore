//
//  SourceManifestParser.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Parses the canonical KagiStore source manifest.
///
/// The manifest is the JSON shape used by mainstream on-device storefronts:
/// a source object with `name`, `apps[]`, and optional `news[]`. Parsing is
/// deliberately lenient about optional metadata and strict about the two
/// things the rest of the pipeline depends on — a feed identity and app
/// entries that carry a bundle identifier.
///
/// Two leniencies matter in practice:
/// - The feed's own `id` field never disagrees with the URL the record was
///   fetched from: the URL is the source's identity, which keeps re-added
///   feeds from duplicating.
/// - A document that is just an array of feed URLs (the plain list dialect)
///   parses as an empty catalog for that identity instead of failing.
public struct SourceManifestParser: Sendable {
    public init() {}

    /// Decoder preconfigured for the formats feeds actually publish.
    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            if let timestamp = try? container.decode(Double.self) {
                return Date(timeIntervalSince1970: timestamp)
            }
            let raw = try container.decode(String.self)
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = iso.date(from: raw) { return date }
            iso.formatOptions = [.withInternetDateTime]
            if let date = iso.date(from: raw) { return date }
            // Some feeds use plain `yyyy-MM-dd`.
            let plain = DateFormatter()
            plain.dateFormat = "yyyy-MM-dd"
            plain.locale = Locale(identifier: "en_US_POSIX")
            plain.timeZone = TimeZone(secondsFromGMT: 0)
            if let date = plain.date(from: raw) { return date }
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unrecognized date format: \(raw)")
        }
        return decoder
    }

    /// Parses manifest bytes that came from `feedURL`.
    public func parse(_ data: Data, feedURL: URL) throws -> AppSource {
        try SourceJSONDocumentSafety.validate(data)
        let prepared = Self.anchoring(feedURL: feedURL, in: data)
        let decoded: AppSource
        do {
            decoded = try Self.makeDecoder().decode(AppSource.self, from: prepared)
        } catch let error as DecodingError {
            throw StoreError.decodingFailed(Self.describe(error))
        } catch {
            throw StoreError.decodingFailed(error.localizedDescription)
        }
        let rootObject = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let featuredSet = Set(rootObject?["featuredApps"] as? [String] ?? [])
        let apps = decoded.apps.map { app in
            guard featuredSet.contains(app.bundleIdentifier), app.featured != true else { return app }
            return StoreApp(
                bundleIdentifier: app.bundleIdentifier,
                name: app.name,
                subtitle: app.subtitle,
                appDescription: app.appDescription,
                developerName: app.developerName,
                iconURL: app.iconURL,
                screenshots: app.screenshots,
                category: app.category,
                versions: app.versions,
                websiteURL: app.websiteURL,
                featured: true)
        }
        return AppSource(
            id: feedURL,
            name: decoded.name,
            identifier: decoded.identifier,
            sourceDescription: decoded.sourceDescription,
            iconURL: decoded.iconURL,
            apps: apps,
            news: decoded.news)
    }

    /// Parses manifest bytes when the feed URL is already known from context.
    public func parse(_ data: Data) throws -> AppSource {
        try parse(data, feedURL: URL(string: "about:blank")!)
    }

    /// Forces the document's identity to `feedURL`.
    ///
    /// Object documents get their `id` rewritten (or inserted); a bare array
    /// of URL strings is wrapped into an object with an empty catalog so a
    /// list-shaped feed still resolves to its own identity.
    private static func anchoring(feedURL: URL, in data: Data) -> Data {
        guard let root = try? JSONSerialization.jsonObject(with: data) else {
            return data
        }
        if var object = root as? [String: Any] {
            object["id"] = feedURL.absoluteString
            return (try? JSONSerialization.data(withJSONObject: object)) ?? data
        }
        if root is [Any] {
            let wrapped: [String: Any] = [
                "id": feedURL.absoluteString,
                "name": feedURL.host ?? "Source",
                "apps": [Any](),
            ]
            return (try? JSONSerialization.data(withJSONObject: wrapped)) ?? data
        }
        return data
    }

    private static func describe(_ error: DecodingError) -> String {
        func pathString(_ context: DecodingError.Context) -> String {
            let path = context.codingPath.map { $0.stringValue }
            return path.isEmpty ? "root" : path.joined(separator: ".")
        }
        switch error {
        case .keyNotFound(let key, let context):
            return "missing key '\(key.stringValue)' at \(pathString(context))"
        case .typeMismatch(_, let context),
            .valueNotFound(_, let context),
            .dataCorrupted(let context):
            return "malformed value at \(pathString(context)) (\(context.debugDescription))"
        @unknown default:
            return "decoding failed"
        }
    }
}
