// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import Signing
import Storage

struct DiscoverLibraryVersionSnapshot: Sendable {
    let bundleIdentifier: String
    let version: String
}

extension StoredDiscoverApp {
    var storefrontPackage: AppPackage {
        AppPackage(
            id: id,
            name: name,
            bundleIdentifier: bundleIdentifier,
            version: version,
            buildNumber: buildNumber,
            updateIdentifier: updateIdentifier,
            downloadURL: downloadURL,
            iconURL: iconURL,
            sourceID: sourceID,
            subtitle: subtitle,
            developerName: developerName,
            developerURL: developerURL,
            appDescription: appDescription,
            releaseNotes: releaseNotes,
            releaseDate: releaseDate,
            minimumOSVersion: minimumOSVersion,
            fileSizeBytes: fileSizeBytes,
            screenshotURLs: screenshotURLs?.compactMap(URL.init(string:)),
            capabilities: capabilities,
            privacyURL: privacyURL,
            appStoreID: appStoreID,
            appStoreURL: appStoreURL,
            sha256: sha256,
            patreonURL: patreonURL,
            requiresPatreon: requiresPatreon,
            isTweaked: isTweaked,
            isFreeAccountCompatible: isFreeAccountCompatible,
            rating: rating,
            category: category,
            urlSchemes: urlSchemes,
            embeddedExtensionIdentifiers: embeddedExtensionIdentifiers
        )
    }
}

enum DiscoverListingDeduplicator {
    static func grouped(_ packages: [AppPackage]) -> [GroupedAppListing] {
        SourceFeedParser().groupAppsByBundleID(packages).map { group in
            GroupedAppListing(bundleIdentifier: group.bundleIdentifier, apps: versionRanked(group.apps))
        }
    }

    static func unique(_ listings: [GroupedAppListing]) -> [GroupedAppListing] {
        grouped(listings.flatMap(\.apps))
    }

    private static func versionRanked(_ packages: [AppPackage]) -> [AppPackage] {
        packages.sorted { lhs, rhs in
            if PreSignValidator.compareVersions(lhs.version, isLessThan: rhs.version) { return false }
            if PreSignValidator.compareVersions(rhs.version, isLessThan: lhs.version) { return true }
            return (lhs.releaseDate ?? .distantPast) > (rhs.releaseDate ?? .distantPast)
        }
    }
}

enum DiscoverPreferenceStore {
    static let watchlistKey = "discover.watchlist.bundleIDs"
    static let alertsKey = "discover.updateAlerts.bundleIDs"
    static let recentlyViewedKey = "discover.recentlyViewed.bundleIDs"

    static func identifiers(from storedValue: String) -> [String] {
        storedValue
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
    }

    static func encodedIdentifiers(_ identifiers: [String]) -> String {
        var unique: [String] = []
        for identifier in identifiers {
            let normalized = identifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !normalized.isEmpty, !unique.contains(normalized) { unique.append(normalized) }
        }
        return unique.joined(separator: "\n")
    }
}

enum SourceFeedKeychainKey {
    static func key(for sourceID: UUID) -> String {
        "discover.encrypted-feed.\(sourceID.uuidString)"
    }
}
