// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Signing
import Storage

struct DiscoverPackageDateSnapshot: Sendable {
    let bundleIdentifier: String
    let updatedAt: Date
}

struct DiscoverListingFilterResult: Sendable {
    let filteredGroups: [GroupedAppListing]
    let updateBundleIdentifiers: Set<String>
}

enum DiscoverListingFilter {
    static func compute(
        groups: [GroupedAppListing],
        updatedDates: [DiscoverPackageDateSnapshot],
        libraryVersions: [DiscoverLibraryVersionSnapshot],
        category: DiscoverCategory,
        query: String,
        sourceID: UUID?
    ) -> DiscoverListingFilterResult {
        let packages = groups.flatMap(\.apps)
        let updateIDs = updateIdentifiers(
            packages: packages,
            libraryVersions: libraryVersions,
            sourceID: sourceID
        )
        let filtered = filteredListings(
            groups: groups,
            updateIDs: updateIDs,
            category: category,
            query: query,
            sourceID: sourceID
        )
        let sorted = sortListings(filtered, updatedDates: updatedDates)
        return DiscoverListingFilterResult(filteredGroups: sorted, updateBundleIdentifiers: updateIDs)
    }

    private static func updateIdentifiers(
        packages: [AppPackage],
        libraryVersions: [DiscoverLibraryVersionSnapshot],
        sourceID: UUID?
    ) -> Set<String> {
        let candidates = sourceID.map { selectedID in packages.filter { $0.sourceID == selectedID } } ?? packages
        var updateIDs = Set<String>()
        for library in libraryVersions {
            guard !Task.isCancelled else { return [] }
            let rawBaseID = library.bundleIdentifier.components(separatedBy: ".clone.").first
                ?? library.bundleIdentifier
            let baseID = rawBaseID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let hasUpdate = candidates.contains { candidate in
                let candidateID = candidate.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                return candidateID == baseID
                    && PreSignValidator.compareVersions(library.version, isLessThan: candidate.version)
            }
            if hasUpdate { updateIDs.insert(baseID) }
        }
        return updateIDs
    }

    private static func filteredListings(
        groups: [GroupedAppListing],
        updateIDs: Set<String>,
        category: DiscoverCategory,
        query: String,
        sourceID: UUID?
    ) -> [GroupedAppListing] {
        groups.compactMap { group -> GroupedAppListing? in
            guard !Task.isCancelled else { return nil }
            let packages = sourceID.map { id in group.apps.filter { $0.sourceID == id } } ?? group.apps
            guard let titlePackage = packages.first else { return nil }
            let normalizedID = group.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let matchesCategory = category == .updates
                ? updateIDs.contains(normalizedID)
                : category.matches(
                    name: titlePackage.name,
                    bundleIdentifier: group.bundleIdentifier,
                    declaredCategory: titlePackage.category
                )
            guard matchesCategory else { return nil }
            if !query.isEmpty {
                let matchesQuery = titlePackage.name.localizedCaseInsensitiveContains(query)
                    || group.bundleIdentifier.localizedCaseInsensitiveContains(query)
                    || (titlePackage.developerName?.localizedCaseInsensitiveContains(query) ?? false)
                guard matchesQuery else { return nil }
            }
            return GroupedAppListing(bundleIdentifier: group.bundleIdentifier, apps: packages)
        }
    }

    private static func sortListings(
        _ listings: [GroupedAppListing],
        updatedDates: [DiscoverPackageDateSnapshot]
    ) -> [GroupedAppListing] {
        let latestDates = Dictionary(grouping: updatedDates, by: {
            $0.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }).mapValues { $0.map(\.updatedAt).max() ?? .distantPast }
        return listings.sorted { left, right in
            let leftKey = left.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let rightKey = right.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let leftDate = latestDates[leftKey] ?? .distantPast
            let rightDate = latestDates[rightKey] ?? .distantPast
            if leftDate != rightDate { return leftDate > rightDate }
            return left.bundleIdentifier.localizedStandardCompare(right.bundleIdentifier) == .orderedAscending
        }
    }
}
