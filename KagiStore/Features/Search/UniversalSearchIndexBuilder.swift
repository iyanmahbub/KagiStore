// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import Storage

struct UniversalCatalogDocumentSnapshot: Sendable {
    let id: UUID
    let name: String
    let bundleIdentifier: String
    let developerName: String?
    let subtitle: String?
    let appDescription: String?
    let version: String
    let releaseDate: Date?
    let updatedAt: Date
    let fileSizeBytes: Int64?
    let minimumOSVersion: String?
    let isFreeAccountCompatible: Bool?
    let isTweaked: Bool?
    let sourceID: UUID
    let downloadURL: URL?
    let iconURL: URL?
    let appStoreID: String?
    let appStoreURL: URL?
    let category: String?
}

struct UniversalLibraryDocumentSnapshot: Sendable {
    let id: UUID
    let name: String
    let bundleIdentifier: String
    let originKind: String
    let injectedTweakNames: [String]
    let version: String
    let addedAt: Date
}

struct UniversalTweakDocumentSnapshot: Sendable {
    let id: UUID
    let name: String
    let kindRaw: String
    let dependencies: [String]
    let importedAt: Date
    let sizeBytes: Int64
    let fileURL: URL
}

struct UniversalNewsDocumentSnapshot: Sendable {
    let id: String
    let title: String
    let appBundleIdentifier: String?
    let detail: String?
    let date: Date?
    let sourceID: UUID
    let sourceName: String
    let url: URL?
}

struct UniversalSourceDocumentSnapshot: Sendable {
    let id: UUID
    let name: String
    let isVerifiedOfficial: Bool
    let isFavorite: Bool
}

struct UniversalSearchIndexSnapshot: Sendable {
    let apps: [UniversalCatalogDocumentSnapshot]
    let library: [UniversalLibraryDocumentSnapshot]
    let tweaks: [UniversalTweakDocumentSnapshot]
    let news: [UniversalNewsDocumentSnapshot]
    let sources: [UniversalSourceDocumentSnapshot]
}

/// Projects SwiftData records into Sendable values before building documents off-main.
enum UniversalSearchIndexBuilder {
    @MainActor
    static func snapshot(
        apps: [StoredDiscoverApp],
        library: [StoredLibraryApp],
        tweaks: [StoredTweak],
        news: [StoredRepoNews],
        sources: [StoredRepoSource]
    ) -> UniversalSearchIndexSnapshot {
        UniversalSearchIndexSnapshot(
            apps: catalogSnapshots(apps),
            library: librarySnapshots(library),
            tweaks: tweakSnapshots(tweaks),
            news: newsSnapshots(news),
            sources: sourceSnapshots(sources)
        )
    }

    @MainActor
    private static func catalogSnapshots(_ apps: [StoredDiscoverApp]) -> [UniversalCatalogDocumentSnapshot] {
        apps.map {
            UniversalCatalogDocumentSnapshot(
                id: $0.id,
                name: $0.name,
                bundleIdentifier: $0.bundleIdentifier,
                developerName: $0.developerName,
                subtitle: $0.subtitle,
                appDescription: $0.appDescription,
                version: $0.version,
                releaseDate: $0.releaseDate,
                updatedAt: $0.updatedAt,
                fileSizeBytes: $0.fileSizeBytes,
                minimumOSVersion: $0.minimumOSVersion,
                isFreeAccountCompatible: $0.isFreeAccountCompatible,
                isTweaked: $0.isTweaked,
                sourceID: $0.sourceID,
                downloadURL: $0.downloadURL,
                iconURL: $0.iconURL,
                appStoreID: $0.appStoreID,
                appStoreURL: $0.appStoreURL,
                category: $0.category
            )
        }
    }

    @MainActor
    private static func librarySnapshots(_ apps: [StoredLibraryApp]) -> [UniversalLibraryDocumentSnapshot] {
        apps.map {
            UniversalLibraryDocumentSnapshot(
                id: $0.id,
                name: $0.name,
                bundleIdentifier: $0.bundleIdentifier,
                originKind: $0.originKind,
                injectedTweakNames: $0.injectedTweakNames,
                version: $0.version,
                addedAt: $0.addedAt
            )
        }
    }

    @MainActor
    private static func tweakSnapshots(_ tweaks: [StoredTweak]) -> [UniversalTweakDocumentSnapshot] {
        tweaks.map {
            UniversalTweakDocumentSnapshot(
                id: $0.id,
                name: $0.name,
                kindRaw: $0.kindRaw,
                dependencies: $0.dependencies,
                importedAt: $0.importedAt,
                sizeBytes: $0.sizeBytes,
                fileURL: $0.fileURL
            )
        }
    }

    @MainActor
    private static func newsSnapshots(_ news: [StoredRepoNews]) -> [UniversalNewsDocumentSnapshot] {
        news.map {
            UniversalNewsDocumentSnapshot(
                id: $0.id,
                title: $0.title,
                appBundleIdentifier: $0.appBundleIdentifier,
                detail: $0.detail,
                date: $0.date,
                sourceID: $0.sourceID,
                sourceName: $0.sourceName,
                url: $0.url
            )
        }
    }

    @MainActor
    private static func sourceSnapshots(_ sources: [StoredRepoSource]) -> [UniversalSourceDocumentSnapshot] {
        sources.map {
            UniversalSourceDocumentSnapshot(
                id: $0.id,
                name: $0.name,
                isVerifiedOfficial: $0.isVerifiedOfficial == true,
                isFavorite: $0.isFavorite
            )
        }
    }

    static func documents(from snapshot: UniversalSearchIndexSnapshot) -> [UniversalSearchDocument] {
        catalogDocuments(snapshot.apps, sources: snapshot.sources)
            + libraryDocuments(snapshot.library)
            + tweakDocuments(snapshot.tweaks)
            + newsDocuments(snapshot.news)
    }

    private static func catalogDocuments(
        _ apps: [UniversalCatalogDocumentSnapshot],
        sources: [UniversalSourceDocumentSnapshot]
    ) -> [UniversalSearchDocument] {
        let sourceLookup = Dictionary(uniqueKeysWithValues: sources.map { ($0.id, $0) })
        return apps.compactMap { app in
            guard !Task.isCancelled else { return nil }
            let source = sourceLookup[app.sourceID]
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

    private static func libraryDocuments(_ apps: [UniversalLibraryDocumentSnapshot]) -> [UniversalSearchDocument] {
        apps.compactMap { app in
            guard !Task.isCancelled else { return nil }
            return UniversalSearchDocument(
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

    private static func tweakDocuments(_ tweaks: [UniversalTweakDocumentSnapshot]) -> [UniversalSearchDocument] {
        tweaks.compactMap { tweak in
            guard !Task.isCancelled else { return nil }
            return UniversalSearchDocument(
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

    private static func newsDocuments(_ news: [UniversalNewsDocumentSnapshot]) -> [UniversalSearchDocument] {
        news.compactMap { story in
            guard !Task.isCancelled else { return nil }
            return UniversalSearchDocument(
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
