//
//  SourceListCodec.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Imports and exports bulk lists of source URLs.
///
/// People move their source collections between tools as plain text — one
/// URL per line — or as a JSON array. KagiStore accepts both on import and
/// exports whichever the caller asks for, deduplicating and validating along
/// the way so a bad line never poisons the catalog.
public enum SourceListCodec {
    public enum Format: String, Sendable {
        /// One URL per line; blank lines and `#` comments are ignored.
        case text
        /// A JSON array of URL strings.
        case json
    }

    public enum ListError: Error, Equatable, Sendable {
        case emptyDocument
        case noValidEntries([String])
        case undecodableJSON(String)
        case documentTooLarge
        case tooManyEntries
    }

    public static let maximumDocumentBytes = 256 * 1_024
    public static let maximumEntries = 100

    /// The outcome of an import: what was accepted and what was skipped.
    public struct ImportResult: Equatable, Sendable {
        /// Unique, valid feed URLs in document order.
        public let urls: [URL]
        /// Lines or entries that could not be understood, for reporting.
        public let rejected: [String]
        /// How many duplicates were collapsed.
        public let duplicatesRemoved: Int

        public init(urls: [URL], rejected: [String], duplicatesRemoved: Int) {
            self.urls = urls
            self.rejected = rejected
            self.duplicatesRemoved = duplicatesRemoved
        }
    }

    /// Parses a document into unique, valid feed URLs.
    public static func importList(_ text: String, format: Format) throws -> ImportResult {
        guard text.utf8.count <= maximumDocumentBytes else { throw ListError.documentTooLarge }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ListError.emptyDocument }

        let candidates: [String]
        if let shared = EncryptedSourceCodec.shareStrings(trimmed) {
            // A shared blob carries its own encoding; the format guess
            // for plain lists does not apply to it.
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
                    let array = try? JSONSerialization.jsonObject(with: data) as? [Any]
                else {
                    throw ListError.undecodableJSON("Expected a JSON array of URL strings")
                }
                candidates = array.map { element in
                    if let string = element as? String { return string }
                    // Also accept [{"url": "..."}] objects.
                    if let object = element as? [String: Any], let url = object["url"] as? String {
                        return url
                    }
                    return ""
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
                url.host != nil
            else {
                rejected.append(candidate)
                continue
            }
            if seen.contains(url) {
                duplicates += 1
            } else {
                seen.insert(url)
                urls.append(url)
            }
        }

        guard !urls.isEmpty else {
            throw ListError.noValidEntries(rejected)
        }
        return ImportResult(
            urls: urls, rejected: rejected,
            duplicatesRemoved: duplicates)
    }

    /// Serializes URLs for export.
    public static func exportList(_ urls: [URL], format: Format) throws -> String {
        switch format {
        case .text:
            return urls.map(\.absoluteString).joined(separator: "\n") + "\n"
        case .json:
            let payload = urls.map(\.absoluteString)
            let data = try JSONSerialization.data(
                withJSONObject: payload,
                options: [.prettyPrinted, .sortedKeys])
            guard let string = String(data: data, encoding: .utf8) else {
                throw ListError.undecodableJSON("Could not encode UTF-8")
            }
            return string
        }
    }

    /// Guesses the format of a document from its first meaningful character.
    public static func detectFormat(_ text: String) -> Format {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix("[") ? .json : .text
    }
}
