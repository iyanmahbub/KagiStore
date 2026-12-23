//
//  LibraryListQueryService.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import KagiStoreKit

enum LibraryListFilter: String, CaseIterable, Identifiable, Hashable, Sendable {
    case all, installed, imported, signed, downloaded, updates, favorites, pinned, smart

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: "All"
        case .installed: "Installed"
        case .imported: "Imported"
        case .signed: "Signed"
        case .downloaded: "Downloaded"
        case .updates: "Updates"
        case .favorites: "Favorites"
        case .pinned: "Pinned"
        case .smart: "Smart"
        }
    }

    var systemImage: String {
        switch self {
        case .all: "square.grid.2x2"
        case .installed: "checkmark.circle"
        case .imported: "square.and.arrow.down"
        case .signed: "signature"
        case .downloaded: "arrow.down.circle"
        case .updates: "arrow.triangle.2.circlepath"
        case .favorites: "star"
        case .pinned: "pin"
        case .smart: "sparkles"
        }
    }

    fileprivate func includes(_ entry: LibraryEntry) -> Bool {
        switch self {
        case .all:
            true
        case .installed:
            entry.status == .installed
        case .imported:
            entry.origin == .file
        case .signed:
            entry.signedWith != nil
        case .downloaded:
            entry.packageURL != nil
        case .updates:
            entry.updateAvailableVersion != nil
        case .favorites:
            entry.isFavorite
        case .pinned:
            entry.isPinned
        case .smart:
            entry.updateAvailableVersion != nil
                || entry.expiryHealth == .expiringSoon
                || (entry.origin == .file && entry.signedWith == nil)
        }
    }
}

/// Filters, sorts Library rows, and reads package sizes away from SwiftUI
/// rendering. Results are cached by store revision, filter, and sort mode.
actor LibraryListQueryService {
    static let shared = LibraryListQueryService()

    private struct Key: Hashable {
        let revision: UInt64
        let sort: StoreConfiguration.LibrarySort
        let filter: LibraryListFilter
    }

    private var cache: [Key: [LibraryEntry]] = [:]
    private var cacheOrder: [Key] = []

    func sortedEntries(
        _ entries: [LibraryEntry],
        revision: UInt64,
        sort: StoreConfiguration.LibrarySort,
        filter: LibraryListFilter = .all
    ) -> [LibraryEntry] {
        let key = Key(revision: revision, sort: sort, filter: filter)
        if let cached = cache[key] { return cached }

        let matching = entries.filter(filter.includes)
        let sorted: [LibraryEntry]
        switch sort {
        case .name:
            sorted = matching.sorted {
                let order = $0.name.localizedCaseInsensitiveCompare($1.name)
                return order == .orderedSame
                    ? $0.bundleIdentifier < $1.bundleIdentifier
                    : order == .orderedAscending
            }
        case .added:
            sorted = matching.sorted {
                $0.importedAt == $1.importedAt
                    ? $0.bundleIdentifier < $1.bundleIdentifier
                    : $0.importedAt > $1.importedAt
            }
        case .version:
            sorted = matching.sorted {
                $0.parsedVersion == $1.parsedVersion
                    ? $0.bundleIdentifier < $1.bundleIdentifier
                    : $0.parsedVersion > $1.parsedVersion
            }
        case .size:
            let sizes = Dictionary(uniqueKeysWithValues: matching.map { ($0.bundleIdentifier, packageSize($0)) })
            sorted = matching.sorted {
                let left = sizes[$0.bundleIdentifier] ?? 0
                let right = sizes[$1.bundleIdentifier] ?? 0
                return left == right
                    ? $0.bundleIdentifier < $1.bundleIdentifier
                    : left > right
            }
        }

        let positions = Dictionary(uniqueKeysWithValues: sorted.enumerated().map {
            ($0.element.bundleIdentifier, $0.offset)
        })
        let organized = sorted.sorted { lhs, rhs in
            if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
            if lhs.isFavorite != rhs.isFavorite { return lhs.isFavorite }
            return (positions[lhs.bundleIdentifier] ?? 0)
                < (positions[rhs.bundleIdentifier] ?? 0)
        }

        cache[key] = organized
        cacheOrder.append(key)
        if cacheOrder.count > 32 {
            let expired = cacheOrder.removeFirst()
            cache.removeValue(forKey: expired)
        }
        return organized
    }

    private func packageSize(_ entry: LibraryEntry) -> Int64 {
        guard let url = entry.packageURL,
            let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        else {
            return 0
        }
        return (attributes[.size] as? Int64) ?? 0
    }
}
