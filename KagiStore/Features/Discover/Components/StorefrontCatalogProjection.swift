// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import Signing
import Storage

/// Precomputed catalog indexes shared by storefront tabs so grouping and ranking do not run in `body`.
struct StorefrontCatalogProjection: Sendable {
    static let empty = StorefrontCatalogProjection(
        listings: [],
        popular: [],
        recent: [],
        categories: [],
        featuredCategories: []
    )

    let listings: [GroupedAppListing]
    let popular: [GroupedAppListing]
    let recent: [GroupedAppListing]
    let categories: [String]
    let featuredCategories: [String]
}

enum StorefrontCatalogProjector {
    static func project(_ packages: [AppPackage]) -> StorefrontCatalogProjection {
        guard !Task.isCancelled else { return .empty }
        let listings = DiscoverListingDeduplicator.grouped(packages)
        let popular = listings.sorted { left, right in
            if left.sourceCount != right.sourceCount { return left.sourceCount > right.sourceCount }
            return left.bundleIdentifier.localizedStandardCompare(right.bundleIdentifier) == .orderedAscending
        }
        let recent = listings.sorted { left, right in
            let leftDate = left.apps.compactMap(\.releaseDate).max() ?? .distantPast
            let rightDate = right.apps.compactMap(\.releaseDate).max() ?? .distantPast
            return leftDate == rightDate
                ? left.bundleIdentifier.localizedStandardCompare(right.bundleIdentifier) == .orderedAscending
                : leftDate > rightDate
        }
        let categories = Set(packages.compactMap { package -> String? in
            guard let category = package.category?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !category.isEmpty else { return nil }
            return category
        }).sorted { $0.localizedStandardCompare($1) == .orderedAscending }

        var categoryCounts: [String: Int] = [:]
        for listing in listings {
            guard !Task.isCancelled else { return .empty }
            let listingCategories = Set(listing.apps.compactMap { package -> String? in
                guard let category = package.category?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !category.isEmpty else { return nil }
                return category
            })
            for category in listingCategories { categoryCounts[category, default: 0] += 1 }
        }
        let featuredCategories = categoryCounts.sorted { left, right in
            left.value == right.value
                ? left.key.localizedStandardCompare(right.key) == .orderedAscending
                : left.value > right.value
        }.prefix(3).map(\.key)

        return StorefrontCatalogProjection(
            listings: listings,
            popular: popular,
            recent: recent,
            categories: categories,
            featuredCategories: Array(featuredCategories)
        )
    }
}
