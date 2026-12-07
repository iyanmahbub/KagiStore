// Copyright (c) KagiStore. All rights reserved.

import Foundation
import SwiftData

@Model
final class StoredRepoSource {
    @Attribute(.unique) var id: UUID
    var name: String
    var url: URL
    var isFavorite: Bool
    init(id: UUID = UUID(), name: String, url: URL, isFavorite: Bool = false) {
        self.id = id; self.name = name; self.url = url; self.isFavorite = isFavorite
    }
}

@Model
final class StoredDiscoverApp {
    @Attribute(.unique) var id: UUID
    var name: String
    var bundleIdentifier: String
    var version: String
    var downloadURL: URL?
    var sourceID: UUID
    var updatedAt: Date
    init(id: UUID = UUID(), name: String, bundleIdentifier: String, version: String, downloadURL: URL?, sourceID: UUID, updatedAt: Date = .now) {
        self.id = id; self.name = name; self.bundleIdentifier = bundleIdentifier; self.version = version
        self.downloadURL = downloadURL; self.sourceID = sourceID; self.updatedAt = updatedAt
    }
}

@Model
final class StoredRepoNews {
    @Attribute(.unique) var id: String
    var title: String
    var date: Date?
    var sourceID: UUID
    var sourceName: String
    var detail: String?
    init(id: String, title: String, date: Date?, sourceID: UUID, sourceName: String, detail: String?) {
        self.id = id; self.title = title; self.date = date; self.sourceID = sourceID
        self.sourceName = sourceName; self.detail = detail
    }
}

@Model
final class StoredLibraryApp {
    @Attribute(.unique) var id: UUID
    var name: String
    var bundleIdentifier: String
    var version: String
    var sourceID: UUID?
    init(id: UUID = UUID(), name: String, bundleIdentifier: String, version: String, sourceID: UUID? = nil) {
        self.id = id; self.name = name; self.bundleIdentifier = bundleIdentifier; self.version = version; self.sourceID = sourceID
    }
}

@Model
final class StoredCertificate {
    @Attribute(.unique) var id: UUID
    var name: String
    var expirationDate: Date?
    init(id: UUID = UUID(), name: String, expirationDate: Date? = nil) {
        self.id = id; self.name = name; self.expirationDate = expirationDate
    }
}

@Model
final class StoredTweak {
    @Attribute(.unique) var id: UUID
    var name: String
    var fileURL: URL
    var isEnabled: Bool
    init(id: UUID = UUID(), name: String, fileURL: URL, isEnabled: Bool = true) {
        self.id = id; self.name = name; self.fileURL = fileURL; self.isEnabled = isEnabled
    }
}

@Model
final class StoredSigningPreset {
    @Attribute(.unique) var id: UUID
    var name: String
    var certificateID: UUID?
    var randomizeBundleIdentifier: Bool
    init(id: UUID = UUID(), name: String, certificateID: UUID? = nil, randomizeBundleIdentifier: Bool = false) {
        self.id = id; self.name = name; self.certificateID = certificateID; self.randomizeBundleIdentifier = randomizeBundleIdentifier
    }
}

/// Creates the application's offline metadata store.
@MainActor
final class PersistenceController {
    let container: ModelContainer

    init(inMemory: Bool = false) throws {
        let schema = Schema([StoredRepoSource.self, StoredDiscoverApp.self, StoredRepoNews.self, StoredLibraryApp.self, StoredCertificate.self, StoredTweak.self, StoredSigningPreset.self])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: inMemory)
        container = try ModelContainer(for: schema, configurations: [configuration])
    }
}

/// Removes disposable files from the application cache directory only.
enum StorageCleaner {
    static func clearCache(fileManager: FileManager = .default) throws {
        guard let cache = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first else { return }
        for item in try fileManager.contentsOfDirectory(at: cache, includingPropertiesForKeys: nil) {
            try fileManager.removeItem(at: item)
        }
    }
}
