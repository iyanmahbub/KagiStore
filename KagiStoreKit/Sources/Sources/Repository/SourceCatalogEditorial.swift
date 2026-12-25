//
//  SourceCatalogEditorial.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

extension SourceCatalog {
    /// Deterministic storefront shelves derived only from publisher metadata.
    /// Rankings and popularity are intentionally absent: feeds provide no
    /// reliable metric for either. The catalog builds these once per snapshot.
    public struct Editorial: Sendable {
        public struct Hero: Sendable {
            public enum Kind: Equatable, Sendable {
                case featured
                case recent
                case catalog
            }

            public let entry: Entry
            public let kind: Kind
        }

        public struct Publisher: Identifiable, Sendable {
            public let name: String
            public let entries: [Entry]
            public var id: String { name.lowercased() }
        }

        public let hero: Hero?
        public let featured: [Entry]
        public let recent: [Entry]
        /// Publishers with at least two distinct catalog entries; no inferred
        /// ranking or app-store ownership is claimed.
        public let publishers: [Publisher]
        /// Featured releases dated in the preceding 30 days; future dates are
        /// excluded. This is a release shelf, not a claim that an app is new.
        public let newAndNoteworthy: [Entry]

        static let empty = Editorial(entries: [], referenceDate: .distantPast)

        init(entries: [Entry], referenceDate: Date) {
            let featured = entries.filter { $0.app.featured == true }
            let recent = entries.filter { $0.newestVersion?.date != nil }.sorted { lhs, rhs in
                let left = lhs.newestVersion?.date ?? .distantPast
                let right = rhs.newestVersion?.date ?? .distantPast
                if left != right { return left > right }
                return lhs.app.name.localizedCaseInsensitiveCompare(rhs.app.name) == .orderedAscending
            }
            if let entry = Self.artworkCandidate(in: featured) {
                hero = Hero(entry: entry, kind: .featured)
            } else if let entry = Self.artworkCandidate(in: recent) {
                hero = Hero(entry: entry, kind: .recent)
            } else if let entry = Self.artworkCandidate(in: entries) {
                hero = Hero(entry: entry, kind: .catalog)
            } else {
                hero = nil
            }
            self.featured = featured
            self.recent = recent
            var publisherEntries: [String: (name: String, entries: [Entry])] = [:]
            for entry in entries {
                guard let name = entry.app.developerName?.trimmingCharacters(in: .whitespacesAndNewlines),
                    !name.isEmpty
                else { continue }
                let key = name.lowercased()
                if var publisher = publisherEntries[key] {
                    publisher.entries.append(entry)
                    publisherEntries[key] = publisher
                } else {
                    publisherEntries[key] = (name, [entry])
                }
            }
            self.publishers = publisherEntries.values.filter { $0.entries.count > 1 }
                .map { Publisher(name: $0.name, entries: $0.entries) }
                .sorted { lhs, rhs in
                    if lhs.entries.count != rhs.entries.count { return lhs.entries.count > rhs.entries.count }
                    return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
                }
            let cutoff = referenceDate.addingTimeInterval(-30 * 24 * 60 * 60)
            self.newAndNoteworthy = recent.filter { entry in
                guard entry.app.featured == true, let date = entry.newestVersion?.date else { return false }
                return date >= cutoff && date <= referenceDate
            }
        }

        /// Prefer published screenshots, then icons, while preserving the
        /// caller's order within each tier. An unillustrated entry is still
        /// usable; the UI must never synthesize publisher artwork.
        private static func artworkCandidate(in entries: [Entry]) -> Entry? {
            entries.first { !$0.app.screenshots.isEmpty }
                ?? entries.first { $0.app.iconURL != nil }
                ?? entries.first
        }
    }
}
