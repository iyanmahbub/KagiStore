// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import Storage

/// Projects SwiftData records into immutable values before handing them to the search actor.
@MainActor
enum UniversalSearchIndexBuilder {
    static func documents(
        apps: [StoredDiscoverApp],
        library: [StoredLibraryApp],
        tweaks: [StoredTweak],
        news: [StoredRepoNews],
        sources: [StoredRepoSource]
    ) -> [UniversalSearchDocument] {
        let sourceLookup = Dictionary(uniqueKeysWithValues: sources.map { ($0.id, $0) })
        return catalogDocuments(apps, sources: sourceLookup)
            + libraryDocuments(library)
            + tweakDocuments(tweaks)
            + newsDocuments(news)
    }

    private static func catalogDocuments(
        _ apps: [StoredDiscoverApp],
        sources: [UUID: StoredRepoSource]
    ) -> [UniversalSearchDocument] {
        apps.map { app in
            let source = sources[app.sourceID]
            return UniversalSearchDocument(
                id: "catalog-\(app.id.uuidString)",
                domain: .catalog,
                title: app.name,
                bundleIdentifier: app.bundleIdentifier,
                developerName: app.developerName,
                subtitle: app.subtitle,
                details: app.appDescription,
                version: app.version,
                updatedAt: app.releaseDate ?? app.updatedAt,
                fileSizeBytes: app.fileSizeBytes,
                minimumOSVersion: app.minimumOSVersion,
                isFreeAccountCompatible: app.isFreeAccountCompatible,
                isOfficialSource: source?.isVerifiedOfficial == true,
                isPinnedSource: source?.isFavorite == true,
                isTweaked: app.isTweaked,
                sourceID: app.sourceID,
                sourceName: source?.name,
                downloadURL: app.downloadURL,
                iconURL: app.iconURL,
                appStoreID: app.appStoreID,
                appStoreURL: app.appStoreURL,
                category: app.category
            )
        }
    }

    private static func libraryDocuments(_ apps: [StoredLibraryApp]) -> [UniversalSearchDocument] {
        apps.map { app in
            UniversalSearchDocument(
                id: "library-\(app.id.uuidString)",
                domain: .library,
                title: app.name,
                bundleIdentifier: app.bundleIdentifier,
                subtitle: app.originKind,
                details: app.injectedTweakNames.joined(separator: " "),
                version: app.version,
                updatedAt: app.addedAt,
                isTweaked: !app.injectedTweakNames.isEmpty
            )
        }
    }

    private static func tweakDocuments(_ tweaks: [StoredTweak]) -> [UniversalSearchDocument] {
        tweaks.map { tweak in
            UniversalSearchDocument(
                id: "tweak-\(tweak.id.uuidString)",
                domain: .tweak,
                title: tweak.name,
                subtitle: tweak.kindRaw,
                details: tweak.dependencies.joined(separator: " "),
                updatedAt: tweak.importedAt,
                fileSizeBytes: tweak.sizeBytes,
                downloadURL: tweak.fileURL,
                category: "Tweaks"
            )
        }
    }

    private static func newsDocuments(_ news: [StoredRepoNews]) -> [UniversalSearchDocument] {
        news.map { story in
            UniversalSearchDocument(
                id: "news-\(story.id)",
                domain: .news,
                title: story.title,
                bundleIdentifier: story.appBundleIdentifier,
                details: story.detail,
                updatedAt: story.date,
                sourceID: story.sourceID,
                sourceName: story.sourceName,
                downloadURL: story.url
            )
        }
    }
}
