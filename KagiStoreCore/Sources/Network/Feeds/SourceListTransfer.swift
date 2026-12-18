// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// One source record in an exported or imported source list.
public struct SourceTransferEntry: Codable, Equatable, Sendable {
    public let name: String
    public let url: URL
    public let mirrorURL: URL?

    public init(name: String, url: URL, mirrorURL: URL? = nil) {
        self.name = name
        self.url = url
        self.mirrorURL = mirrorURL
    }
}

/// A source-list import after URL normalization and duplicate removal.
public struct SourceListImportResult: Equatable, Sendable {
    public let entries: [SourceTransferEntry]
    public let duplicateCount: Int

    public init(entries: [SourceTransferEntry], duplicateCount: Int) {
        self.entries = entries
        self.duplicateCount = duplicateCount
    }
}

/// Normalizes batch source links and encodes portable source-list exports.
public struct SourceListTransfer: Sendable {
    public enum TransferError: LocalizedError, Equatable, Sendable {
        case invalidTextEncoding
        case noValidSources
        case unsupportedFormatVersion(Int)

        public var errorDescription: String? {
            switch self {
            case .invalidTextEncoding: "The selected source list is not valid UTF-8 text."
            case .noValidSources: "No valid repository URLs were found in the source list."
            case .unsupportedFormatVersion(let version):
                "Source list format version \(version) is not supported."
            }
        }
    }

    private struct Document: Codable {
        let formatVersion: Int
        let sources: [SourceTransferEntry]
    }

    private let parser: SourceFeedParser

    public init(parser: SourceFeedParser = SourceFeedParser()) {
        self.parser = parser
    }

    /// Parses JSON source lists, plain URL arrays, or newline-separated links.
    public func parse(data: Data) throws -> SourceListImportResult {
        if let document = try? JSONDecoder().decode(Document.self, from: data) {
            guard document.formatVersion == 1 else {
                throw TransferError.unsupportedFormatVersion(document.formatVersion)
            }
            return try normalize(document.sources)
        }
        if let entries = try? JSONDecoder().decode([SourceTransferEntry].self, from: data) {
            return try normalize(entries)
        }
        if let urls = try? JSONDecoder().decode([String].self, from: data) {
            return try parseLines(urls.joined(separator: "\n"))
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw TransferError.invalidTextEncoding
        }
        return try parseLines(text)
    }

    /// Parses newline-separated URLs and supported source deep links in stable input order.
    public func parseLines(_ text: String) throws -> SourceListImportResult {
        let values = text.components(separatedBy: .newlines).compactMap { rawValue -> String? in
            let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty, !value.hasPrefix("#") else { return nil }
            return value
        }
        let entries = values.compactMap { value -> SourceTransferEntry? in
            guard let url = try? normalizedImportURL(value) else { return nil }
            return SourceTransferEntry(name: suggestedName(for: url), url: url)
        }
        guard !entries.isEmpty else { throw TransferError.noValidSources }
        return try normalize(entries)
    }

    /// Creates a versioned, pretty-printed JSON file payload.
    public func encodeJSON(_ entries: [SourceTransferEntry]) throws -> Data {
        let document = Document(formatVersion: 1, sources: try normalize(entries).entries)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(document)
    }

    /// Produces a shareable newline-delimited URL list.
    public func encodeText(_ entries: [SourceTransferEntry]) throws -> String {
        let normalized = try normalize(entries)
        return normalized.entries.map { $0.url.absoluteString }.joined(separator: "\n")
    }

    private func normalize(_ entries: [SourceTransferEntry]) throws -> SourceListImportResult {
        var seen = Set<String>()
        var unique: [SourceTransferEntry] = []
        var duplicates = 0
        for entry in entries {
            let url = try normalizedImportURL(entry.url.absoluteString)
            let key = url.absoluteString
            guard seen.insert(key).inserted else {
                duplicates += 1
                continue
            }
            let mirror = try entry.mirrorURL.map { try parser.normalizeSourceURL($0) }
            let name = entry.name.trimmingCharacters(in: .whitespacesAndNewlines)
            unique.append(SourceTransferEntry(
                name: name.isEmpty ? suggestedName(for: url) : name,
                url: url,
                mirrorURL: mirror
            ))
        }
        guard !unique.isEmpty else { throw TransferError.noValidSources }
        return SourceListImportResult(entries: unique, duplicateCount: duplicates)
    }

    private func normalizedImportURL(_ value: String) throws -> URL {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "kagistore" || scheme == "altstore" else {
            return try parser.normalizeSourceURL(trimmed)
        }
        guard let embedded = components.queryItems?.first(where: {
            ["url", "source", "repository"].contains($0.name.lowercased())
        })?.value else {
            throw SourceFeedParser.ParseError.invalidSourceURL
        }
        return try parser.normalizeSourceURL(embedded)
    }

    private func suggestedName(for url: URL) -> String {
        if let host = url.host, host.lowercased() == "github.com" {
            let parts = url.pathComponents.filter { $0 != "/" }
            if parts.count > 1 { return parts[1] }
        }
        return url.host ?? url.lastPathComponent
    }
}
