//
//  BulkSourceListCodec.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// One repository URL in a list, with the two things a bulk import must keep:
/// its position and whether it is enabled.
public struct SourceListEntry: Codable, Sendable, Equatable, Hashable, Identifiable {
    /// Absolute `http`/`https` URL, as written in the list.
    public let url: String
    /// Whether refresh and search use this source.
    public var isEnabled: Bool
    /// Optional display name; the URL is authoritative.
    public var name: String?

    public var id: String { Self.key(url) }

    /// The comparison key: scheme and host lowercased, path untouched. Two
    /// sources differing only in host case are the same source.
    public static func key(_ url: String) -> String {
        guard let parsed = URL(string: url), let host = parsed.host else { return url }
        return (parsed.scheme?.lowercased() ?? "") + "://" + host.lowercased()
            + (parsed.path.isEmpty ? "" : parsed.path)
    }

    /// Validates the URL rather than accepting whatever a paste produced.
    public init?(url: String, isEnabled: Bool = true, name: String? = nil) {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsed = URL(string: trimmed), let scheme = parsed.scheme?.lowercased(),
            scheme == "http" || scheme == "https", let host = parsed.host, !host.isEmpty,
            !trimmed.contains(" "), trimmed.utf8.count <= 2_048
        else { return nil }
        self.url = trimmed
        self.isEnabled = isEnabled
        self.name = name
    }
}

/// An ordered list of sources with per-entry enabled state.
///
/// Order is the user's: reordering is a drag, and an import that sorts URLs
/// alphabetically has silently thrown that away. Duplicates collapse onto the
/// first occurrence so a list pasted twice behaves like a list pasted once.
public struct SourceListDocument: Sendable, Equatable {
    public private(set) var entries: [SourceListEntry]

    public init(entries: [SourceListEntry] = []) {
        var seen = Set<String>()
        self.entries = entries.filter { seen.insert($0.id).inserted }
    }

    public var enabledEntries: [SourceListEntry] {
        entries.filter(\.isEnabled)
    }

    public var isEmpty: Bool { entries.isEmpty }

    public func entry(url: String) -> SourceListEntry? {
        let key = SourceListEntry.key(url)
        return entries.first { $0.id == key }
    }

    /// Adds at the end, or updates the state of the entry already present.
    public mutating func upsert(_ entry: SourceListEntry) {
        if let index = entries.firstIndex(where: { $0.id == entry.id }) {
            entries[index].isEnabled = entry.isEnabled
            if let name = entry.name { entries[index].name = name }
            return
        }
        entries.append(entry)
    }

    public mutating func setEnabled(_ enabled: Bool, forURL url: String) {
        guard let index = entries.firstIndex(where: { $0.id == SourceListEntry.key(url) }) else {
            return
        }
        entries[index].isEnabled = enabled
    }

    /// Drag reorder: moves one entry to a new index, clamped.
    public mutating func move(from source: Int, to destination: Int) {
        guard entries.indices.contains(source) else { return }
        let clamped = min(max(0, destination), entries.count - 1)
        guard clamped != source else { return }
        let entry = entries.remove(at: source)
        entries.insert(entry, at: clamped)
    }

    public mutating func remove(url: String) {
        entries.removeAll { $0.id == SourceListEntry.key(url) }
    }
}

/// Import and export of a whole source list, in the two shapes users have.
///
/// A `.txt` is one URL per line; a line starting with `#` is a disabled source
/// when what follows is a URL, and a comment otherwise. A `.json` is either a
/// bare array of URL strings, an array of `{url, enabled, name}` objects, or an
/// object with a `sources` array — the three shapes the tools that export these
/// files actually write.
///
/// A bulk import is not a validation contest: a bad line is *skipped and
/// reported* with its number, because refusing a 300-line paste over one typo is
/// how people lose their lists. Structural problems — more than 500 entries, or
/// JSON that is not JSON — throw instead.
public enum BulkSourceListCodec {
    /// The most sources one list may hold.
    public static let maximumEntries = 500
    /// The largest list document read.
    public static let maximumDocumentBytes = 1_024 * 1_024

    public enum Format: String, Sendable, Equatable, CaseIterable {
        case text
        case json

        public var fileExtension: String { self == .json ? "json" : "txt" }

        public static func inferred(fromFileName fileName: String?) -> Format {
            guard let fileName else { return .text }
            return (fileName as NSString).pathExtension.lowercased() == "json" ? .json : .text
        }
    }

    /// A line or array element that produced no source.
    public struct Skipped: Sendable, Equatable {
        public enum Reason: String, Sendable, Equatable {
            /// Not an absolute `http(s)` URL.
            case notAnHTTPURL
            /// A comment, not a source.
            case comment
            /// The same source already appeared earlier in the list.
            case duplicate
            /// An entry the format defines but this build cannot read.
            case unreadableObject
            /// Past the 500-source limit of one list.
            case beyondLimit
        }

        public let position: Int
        public let text: String
        public let reason: Reason
    }

    public struct ImportReport: Sendable, Equatable {
        public let document: SourceListDocument
        public let skipped: [Skipped]
        public let format: Format

        public var summary: String {
            let enabled = document.enabledEntries.count
            let disabled = document.entries.count - enabled
            var line = "Imported \(document.entries.count) sources (\(enabled) enabled"
            if disabled > 0 { line += ", \(disabled) disabled" }
            line += ")"
            if !skipped.isEmpty { line += "; \(skipped.count) lines skipped" }
            return line + "."
        }
    }

    public enum Failure: Error, LocalizedError, Equatable {
        case empty
        case tooLarge(Int)
        case tooManyEntries(Int)
        case malformedJSON(String)

        public var errorDescription: String? {
            switch self {
            case .empty:
                return "The source list is empty."
            case .tooLarge(let limit):
                return "The source list exceeds the \(limit)-byte import limit."
            case .tooManyEntries(let limit):
                return "The source list holds more than \(limit) sources."
            case .malformedJSON(let detail):
                return "The source list is not valid JSON: \(detail)"
            }
        }
    }

    /// Reads a list. `format` is inferred from the text when not given.
    public static func importList(_ text: String, format: Format? = nil) throws
        -> ImportReport
    {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw Failure.empty
        }
        guard text.utf8.count <= maximumDocumentBytes else {
            throw Failure.tooLarge(maximumDocumentBytes)
        }
        let resolved = format ?? detectFormat(text)
        switch resolved {
        case .json:
            return try importJSON(text)
        case .text:
            return importText(text)
        }
    }

    /// JSON when the first non-space character is `[` or `{`, text otherwise.
    public static func detectFormat(_ text: String) -> Format {
        let head = text.drop { $0.isWhitespace }
        return (head.first == "[" || head.first == "{") ? .json : .text
    }

    public static func importText(_ text: String) -> ImportReport {
        var document = SourceListDocument()
        var skipped: [Skipped] = []
        var seen = Set<String>()
        for (index, rawLine) in text.split(
            omittingEmptySubsequences: false, whereSeparator: \.isNewline
        ).enumerated() {
            let position = index + 1
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            var isEnabled = true
            var candidate = line
            if candidate.hasPrefix("#") {
                let rest = String(candidate.dropFirst()).trimmingCharacters(in: .whitespaces)
                if SourceListEntry(url: rest) != nil {
                    isEnabled = false
                    candidate = rest
                } else {
                    skipped.append(
                        Skipped(position: position, text: line, reason: .comment))
                    continue
                }
            }
            guard let entry = SourceListEntry(url: candidate, isEnabled: isEnabled) else {
                skipped.append(
                    Skipped(position: position, text: line, reason: .notAnHTTPURL))
                continue
            }
            guard seen.insert(entry.id).inserted else {
                skipped.append(Skipped(position: position, text: line, reason: .duplicate))
                continue
            }
            guard document.entries.count < maximumEntries else {
                skipped.append(Skipped(position: position, text: line, reason: .beyondLimit))
                continue
            }
            document.upsert(entry)
        }
        return ImportReport(document: document, skipped: skipped, format: .text)
    }

    public static func importJSON(_ text: String) throws -> ImportReport {
        guard let data = text.data(using: .utf8) else { throw Failure.empty }
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw Failure.malformedJSON(error.localizedDescription)
        }
        // Accept a bare array or an object with a `sources`/`repos` array.
        let array: [Any]
        if let items = object as? [Any] {
            array = items
        } else if let root = object as? [String: Any],
            let items = (root["sources"] ?? root["repos"] ?? root["repositories"]) as? [Any]
        {
            array = items
        } else {
            throw Failure.malformedJSON("expected an array, or an object with a sources array")
        }
        guard array.count <= maximumEntries else {
            throw Failure.tooManyEntries(maximumEntries)
        }
        var document = SourceListDocument()
        var skipped: [Skipped] = []
        var seen = Set<String>()
        for (index, item) in array.enumerated() {
            let position = index + 1
            let urlText: String
            var isEnabled = true
            var name: String?
            if let string = item as? String {
                urlText = string
            } else if let dictionary = item as? [String: Any],
                let url = (dictionary["url"] ?? dictionary["sourceURL"] ?? dictionary["address"])
                    as? String
            {
                urlText = url
                if let flag = dictionary["enabled"] as? Bool ?? dictionary["isEnabled"] as? Bool {
                    isEnabled = flag
                }
                name = (dictionary["name"] ?? dictionary["title"]) as? String
            } else {
                skipped.append(
                    Skipped(
                        position: position, text: String(describing: item),
                        reason: .unreadableObject))
                continue
            }
            guard let entry = SourceListEntry(url: urlText, isEnabled: isEnabled, name: name)
            else {
                skipped.append(
                    Skipped(position: position, text: urlText, reason: .notAnHTTPURL))
                continue
            }
            guard seen.insert(entry.id).inserted else {
                skipped.append(Skipped(position: position, text: urlText, reason: .duplicate))
                continue
            }
            document.upsert(entry)
        }
        return ImportReport(document: document, skipped: skipped, format: .json)
    }

    /// Writes the list back out in the same order, with disabled entries marked.
    public static func exportList(
        _ document: SourceListDocument, format: Format
    ) -> String {
        switch format {
        case .text:
            var lines: [String] = ["# KagiStore sources: \(document.entries.count)"]
            for entry in document.entries {
                lines.append(entry.isEnabled ? entry.url : "# " + entry.url)
            }
            return lines.joined(separator: "\n") + "\n"
        case .json:
            var items: [[String: Any]] = []
            for entry in document.entries {
                var item: [String: Any] = ["url": entry.url, "enabled": entry.isEnabled]
                if let name = entry.name { item["name"] = name }
                items.append(item)
            }
            let root: [String: Any] = ["sources": items]
            guard
                let data = try? JSONSerialization.data(
                    withJSONObject: root, options: [.prettyPrinted, .sortedKeys]),
                let text = String(data: data, encoding: .utf8)
            else {
                return "{\"sources\":[]}"
            }
            return text + "\n"
        }
    }
}
