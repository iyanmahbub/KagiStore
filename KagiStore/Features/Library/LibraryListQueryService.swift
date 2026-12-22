//
//  LibraryListQueryService.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import KagiStoreKit

/// Sorts Library rows and reads package sizes away from SwiftUI rendering.
/// Results are keyed by the store revision and selected sort mode.
actor LibraryListQueryService {
    static let shared = LibraryListQueryService()

    private struct Key: Hashable {
        let revision: UInt64
        let sort: StoreConfiguration.LibrarySort
    }

    private var cache: [Key: [LibraryEntry]] = [:]
    private var cacheOrder: [Key] = []

    func sortedEntries(
        _ entries: [LibraryEntry],
        revision: UInt64,
        sort: StoreConfiguration.LibrarySort
    ) -> [LibraryEntry] {
        let key = Key(revision: revision, sort: sort)
        if let cached = cache[key] { return cached }

        let sorted: [LibraryEntry]
        switch sort {
        case .name:
            sorted = entries.sorted {
                let order = $0.name.localizedCaseInsensitiveCompare($1.name)
                return order == .orderedSame
                    ? $0.bundleIdentifier < $1.bundleIdentifier
                    : order == .orderedAscending
            }
        case .added:
            sorted = entries.sorted {
                $0.importedAt == $1.importedAt
                    ? $0.bundleIdentifier < $1.bundleIdentifier
                    : $0.importedAt > $1.importedAt
            }
        case .version:
            sorted = entries.sorted {
                $0.parsedVersion == $1.parsedVersion
                    ? $0.bundleIdentifier < $1.bundleIdentifier
                    : $0.parsedVersion > $1.parsedVersion
            }
        case .size:
            let sizes = Dictionary(uniqueKeysWithValues: entries.map { ($0.bundleIdentifier, packageSize($0)) })
            sorted = entries.sorted {
                let left = sizes[$0.bundleIdentifier] ?? 0
                let right = sizes[$1.bundleIdentifier] ?? 0
                return left == right
                    ? $0.bundleIdentifier < $1.bundleIdentifier
                    : left > right
            }
        }

        cache[key] = sorted
        cacheOrder.append(key)
        if cacheOrder.count > 8 {
            let expired = cacheOrder.removeFirst()
            cache.removeValue(forKey: expired)
        }
        return sorted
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
