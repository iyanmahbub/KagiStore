// Copyright (c) KagiStore. All rights reserved.

import Foundation
import SwiftData

extension PersistenceController {
    static func makeContainer(
        for schema: Schema,
        inMemory: Bool
    ) throws -> (container: ModelContainer, isInMemory: Bool) {
        if inMemory {
            let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
            return (try ModelContainer(for: schema, configurations: [configuration]), true)
        }

        let fileManager = FileManager.default
        let appGroupIdentifier = (Bundle.main.object(forInfoDictionaryKey: "AppGroupIdentifier") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var directories: [URL] = []
        if let appGroupIdentifier,
           !appGroupIdentifier.isEmpty,
           !appGroupIdentifier.contains("$("),
           let groupContainer = fileManager.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier) {
            directories.append(
                groupContainer
                    .appendingPathComponent("Library", isDirectory: true)
                    .appendingPathComponent("Application Support", isDirectory: true)
            )
        }
        if let localDirectory = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
           !directories.contains(localDirectory) {
            // App Group unavailable (for example after third-party re-signing): use the
            // containing app's private Application Support directory instead.
            directories.append(localDirectory)
        }
        if directories.isEmpty {
            directories.append(fileManager.temporaryDirectory.appendingPathComponent("KagiStore", isDirectory: true))
        }

        for directory in directories {
            do {
                try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
                let storeURL = directory.appendingPathComponent(storeFileName)
                let configuration = ModelConfiguration(schema: schema, url: storeURL)
                return (try ModelContainer(for: schema, configurations: [configuration]), false)
            } catch {
                // Try the next writable location before falling back to volatile storage.
                continue
            }
        }

        // Storage failure must not prevent the main scene from launching.
        let fallback = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        return (try ModelContainer(for: schema, configurations: [fallback]), true)
    }
}
