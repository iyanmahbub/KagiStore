//
//  SourceListCodec.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Imports and exports bulk source lists and portable source preferences.
///
/// URL-only text/JSON lists remain interoperable with existing clients. The
/// versioned settings document additionally preserves disabled feeds, display
/// names, favorites and order without exporting cache state or credentials.
public enum SourceListCodec {
    public enum Format: String, Sendable {
        /// One URL per line; blank lines and # comments are ignored.
        case text
        /// A JSON array of URL strings or a versioned source-settings object.
        case json
    }

    public enum ListError: Error, Equatable, Sendable {
        case emptyDocument
        case noValidEntries([String])
        case undecodableJSON(String)
        case documentTooLarge
        case tooManyEntries
        case unsupportedSchemaVersion
    }

    public static let maximumDocumentBytes = 256 * 1_024
    /// Match large source collections while keeping the imported document bounded.
    public static let maximumEntries = 500

    /// Portable preferences only; refresh timestamps, errors and cache data
    /// deliberately stay local to the device.
    public struct PortableSourceSettings: Equatable, Sendable {
        public let displayName: String?
        public let isEnabled: Bool
        public let isFavorite: Bool
        public let showsNews: Bool
        public let sortOrder: Int

        public init(
            displayName: String? = nil,
            isEnabled: Bool = true,
            isFavorite: Bool = false,
            showsNews: Bool = true,
            sortOrder: Int = 0
        ) {
            self.displayName = displayName
            self.isEnabled = isEnabled
            self.isFavorite = isFavorite
            self.showsNews = showsNews
            self.sortOrder = sortOrder
        }
    }

    /// The outcome of an import: unique URLs plus optional portable settings.
    public struct ImportResult: Equatable, Sendable {
        public let urls: [URL]
        public let rejected: [String]
        public let duplicatesRemoved: Int
        public let settingsByURL: [URL: PortableSourceSettings]

        public init(
            urls: [URL],
            rejected: [String],
            duplicatesRemoved: Int,
            settingsByURL: [URL: PortableSourceSettings] = [:]
        ) {
            self.urls = urls
            self.rejected = rejected
            self.duplicatesRemoved = duplicatesRemoved
            self.settingsByURL = settingsByURL
        }
    }

    private struct SettingsDocument: Decodable {
        let schemaVersion: Int
        let sources: [SettingsEntry]
    }

    private struct SettingsEntry: Decodable {
        let url: String
        let displayName: String?
        let isEnabled: Bool?
        let isFavorite: Bool?
        let showsNews: Bool?
        let sortOrder: Int?
    }

    /// Parses a document into unique, bounded HTTP(S) feed URLs.
    public static func importList(_ text: String, format: Format) throws -> ImportResult {
        guard text.utf8.count <= maximumDocumentBytes else { throw ListError.documentTooLarge }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ListError.emptyDocument }

        var settings: [URL: PortableSourceSettings] = [:]
        let candidates: [String]
        if let shared = EncryptedSourceCodec.shareStrings(trimmed) {
            candidates = shared
        } else {
            switch format {
            case .text:
                candidates =
                    trimmed
                    .components(separatedBy: .newlines)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty && !$0.hasPrefix("#") }
            case .json:
                guard let data = text.data(using: .utf8),
                    let root = try? JSONSerialization.jsonObject(with: data)
                else {
                    throw ListError.undecodableJSON("Expected a JSON array or versioned source-settings object.")
                }
                if let array = root as? [Any] {
                    candidates = array.map { element in
                        if let string = element as? String { return string }
                        if let object = element as? [String: Any], let url = object["url"] as? String {
                            return url
                        }
                        return ""
                    }
                } else if root is [String: Any] {
                    let document: SettingsDocument
                    do {
                        document = try JSONDecoder().decode(SettingsDocument.self, from: data)
                    } catch {
                        throw ListError.undecodableJSON("The source-settings document is malformed.")
                    }
                    guard document.schemaVersion == 1 else { throw ListError.unsupportedSchemaVersion }
                    candidates = document.sources.map(\.url)
                    for entry in document.sources {
                        guard let url = URL(string: entry.url),
                            let scheme = url.scheme?.lowercased(),
                            scheme == "https" || scheme == "http",
                            url.host != nil,
                            url.user == nil, url.password == nil
                        else { continue }
                        let safeName = entry.displayName.map { rawName in
                            let scalars = rawName.unicodeScalars.filter {
                                !CharacterSet.controlCharacters.contains($0)
                            }
                            return String(String.UnicodeScalarView(scalars.prefix(120)))
                                .trimmingCharacters(in: .whitespacesAndNewlines)
                        }
                        settings[url] = PortableSourceSettings(
                            displayName: safeName?.isEmpty == false ? safeName : nil,
                            isEnabled: entry.isEnabled ?? true,
                            isFavorite: entry.isFavorite ?? false,
                            showsNews: entry.showsNews ?? true,
                            sortOrder: max(0, min(entry.sortOrder ?? 0, maximumEntries * 10)))
                    }
                } else {
                    throw ListError.undecodableJSON("Expected a JSON array or versioned source-settings object.")
                }
            }
        }

        guard candidates.count <= maximumEntries else { throw ListError.tooManyEntries }
        var seen = Set<URL>()
        var urls: [URL] = []
        var rejected: [String] = []
        var duplicates = 0
        for candidate in candidates {
            guard let url = URL(string: candidate),
                let scheme = url.scheme?.lowercased(),
                scheme == "https" || scheme == "http",
                url.host != nil, url.user == nil, url.password == nil
            else {
                rejected.append(candidate)
                continue
            }
            if seen.insert(url).inserted {
                urls.append(url)
            } else {
                duplicates += 1
            }
        }
        guard !urls.isEmpty else { throw ListError.noValidEntries(rejected) }
        return ImportResult(
            urls: urls,
            rejected: rejected,
            duplicatesRemoved: duplicates,
            settingsByURL: settings.filter { seen.contains($0.key) })
    }

    /// Serializes URL-only lists for compatibility with existing clients.
    public static func exportList(_ urls: [URL], format: Format) throws -> String {
        guard urls.count <= maximumEntries else { throw ListError.tooManyEntries }
        switch format {
        case .text:
            return urls.map(\.absoluteString).joined(separator: "\n") + "\n"
        case .json:
            let data = try JSONSerialization.data(
                withJSONObject: urls.map(\.absoluteString),
                options: [.prettyPrinted, .sortedKeys])
            guard let string = String(data: data, encoding: .utf8) else {
                throw ListError.undecodableJSON("Could not encode UTF-8")
            }
            return string
        }
    }

    /// Exports all sources, including disabled ones, in a portable versioned
    /// format. Local cache, refresh history and discovery credentials are omitted.
    public static func exportSettings(_ records: [SourceRecord]) throws -> String {
        guard records.count <= maximumEntries else { throw ListError.tooManyEntries }
        let entries: [[String: Any]] = records.sorted {
            if $0.isFavorite != $1.isFavorite { return $0.isFavorite }
            if $0.sortOrder != $1.sortOrder { return $0.sortOrder < $1.sortOrder }
            return $0.feedURL.absoluteString < $1.feedURL.absoluteString
        }.map { record in
            [
                "url": record.feedURL.absoluteString,
                "displayName": record.hasCustomDisplayName ? record.displayName : "",
                "isEnabled": record.isEnabled,
                "isFavorite": record.isFavorite,
                "showsNews": record.showsNews,
                "sortOrder": record.sortOrder,
            ]
        }
        let data = try JSONSerialization.data(
            withJSONObject: ["schemaVersion": 1, "sources": entries],
            options: [.prettyPrinted, .sortedKeys])
        guard let string = String(data: data, encoding: .utf8) else {
            throw ListError.undecodableJSON("Could not encode UTF-8")
        }
        return string
    }

    /// Guesses the format from the first meaningful character.
    public static func detectFormat(_ text: String) -> Format {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix("[") || trimmed.hasPrefix("{") ? .json : .text
    }
}
