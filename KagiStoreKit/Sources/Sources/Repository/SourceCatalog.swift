//
//  SourceCatalog.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// The merged view over every enabled source.
///
/// KagiStore treats sources as independent publishers that may well ship the
/// same app — a store, an emulator, a utility mirrored in three feeds. The
/// catalog merges them into one list keyed by bundle identifier, keeps the
/// newest version each publisher offers, and records where every copy came
/// from so the UI can offer a source choice at install time.
public struct SourceCatalog: Sendable {
    /// One app as seen across all sources.
    public struct Entry: Sendable {
        /// The app with its versions merged from every source.
        public let app: StoreApp
        /// Sources that publish this app, in catalog order.
        public let sources: [URL]
        /// The newest version available anywhere.
        public let newestVersion: AppVersion?

        public init(app: StoreApp, sources: [URL], newestVersion: AppVersion?) {
            self.app = app
            self.sources = sources
            self.newestVersion = newestVersion
        }
    }

    /// The parsed sources the catalog was built from, in order.
    public let sources: [AppSource]
    /// Merged entries sorted by display name.
    public let entries: [Entry]
    /// Bundle identifiers mapped to their merged entry index.
    private let index: [String: Int]
    /// Alphabetical category slices built once with the catalog, not during
    /// SwiftUI body evaluation.
    private let entriesByCategory: [AppCategory: [Entry]]
    /// Categories represented by at least one catalog entry, in display order.
    public let availableCategories: [AppCategory]

    public init(sources: [AppSource]) {
        self.sources = sources

        var merged: [String: (app: StoreApp, sources: [URL])] = [:]
        var order: [String] = []

        for source in sources {
            for app in source.apps {
                if var existing = merged[app.bundleIdentifier] {
                    existing.app = Self.merge(existing.app, with: app)
                    if !existing.sources.contains(source.id) {
                        existing.sources.append(source.id)
                    }
                    merged[app.bundleIdentifier] = existing
                } else {
                    merged[app.bundleIdentifier] = (app, [source.id])
                    order.append(app.bundleIdentifier)
                }
            }
        }

        var built: [Entry] = []
        var builtIndex: [String: Int] = [:]
        for identifier in order {
            guard let value = merged[identifier] else { continue }
            let newest = value.app.versions.max { $0.parsedVersion < $1.parsedVersion }
            let entry = Entry(
                app: value.app, sources: value.sources,
                newestVersion: newest)
            builtIndex[identifier] = built.count
            built.append(entry)
        }

        let sortedEntries = built.sorted {
            $0.app.name.localizedCaseInsensitiveCompare($1.app.name) == .orderedAscending
        }
        self.entries = sortedEntries

        // Build all stable lookup structures once, away from view rendering.
        var sortedIndex: [String: Int] = [:]
        var categoryEntries: [AppCategory: [Entry]] = [:]
        for (position, entry) in sortedEntries.enumerated() {
            sortedIndex[entry.app.bundleIdentifier] = position
            categoryEntries[entry.app.category, default: []].append(entry)
        }
        self.index = sortedIndex
        self.entriesByCategory = categoryEntries
        self.availableCategories = AppCategory.allCases.filter {
            categoryEntries[$0]?.isEmpty == false
        }
    }

    public var appCount: Int { entries.count }

    /// Looks up a merged entry by bundle identifier.
    public func entry(bundleIdentifier: String) -> Entry? {
        guard let position = index[bundleIdentifier] else { return nil }
        return entries[position]
    }

    /// Case-insensitive search over names, subtitles, developers, and
    /// bundle identifiers.
    public func search(_ query: String) -> [Entry] {
        search(query, category: nil)
    }

    /// Searches a pre-indexed category slice when one is selected, preserving
    /// the catalog's stable alphabetical order and avoiding a second filter
    /// pass in view code.
    public func search(_ query: String, category: AppCategory?) -> [Entry] {
        let candidates = category.map { entries(category: $0) } ?? entries
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return candidates }
        return candidates.filter { entry in
            entry.app.name.localizedCaseInsensitiveContains(needle)
                || entry.app.subtitle?.localizedCaseInsensitiveContains(needle) == true
                || entry.app.developerName?.localizedCaseInsensitiveContains(needle) == true
                || entry.app.bundleIdentifier.localizedCaseInsensitiveContains(needle)
        }
    }

    /// Entries restricted to one category.
    public func entries(category: AppCategory) -> [Entry] {
        entriesByCategory[category] ?? []
    }

    /// Every news item from every source, newest first.
    public func news() -> [SourceNewsItem] {
        sources
            .flatMap(\.news)
            .sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
    }

    /// Which sources publish a given app, in catalog order.
    public func sources(publishing bundleIdentifier: String) -> [AppSource] {
        guard let entry = entry(bundleIdentifier: bundleIdentifier) else { return [] }
        return sources.filter { source in entry.sources.contains(source.id) }
    }

    // MARK: - Merging

    /// Merges two publishes of the same bundle identifier.
    ///
    /// Metadata from the first source wins for descriptive fields (it is the
    /// one the user ordered first); versions are unioned so an update listed
    /// by a secondary source is still visible.
    private static func merge(_ primary: StoreApp, with secondary: StoreApp) -> StoreApp {
        var versions = primary.versions
        for version in secondary.versions where !versions.contains(version) {
            versions.append(version)
        }
        versions.sort { $0.parsedVersion > $1.parsedVersion }

        return StoreApp(
            bundleIdentifier: primary.bundleIdentifier,
            name: primary.name,
            subtitle: primary.subtitle ?? secondary.subtitle,
            appDescription: primary.appDescription ?? secondary.appDescription,
            developerName: primary.developerName ?? secondary.developerName,
            iconURL: primary.iconURL ?? secondary.iconURL,
            category: primary.category == .other ? secondary.category : primary.category,
            versions: versions,
            websiteURL: primary.websiteURL ?? secondary.websiteURL
        )
    }
}
