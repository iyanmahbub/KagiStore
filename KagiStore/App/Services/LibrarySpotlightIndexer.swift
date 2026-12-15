// Copyright (c) KagiStore. All rights reserved.

import CoreSpotlight
import os
import Storage
import UniformTypeIdentifiers
import Foundation

private struct LibrarySpotlightSnapshot: Sendable {
    let identifier: String
    let title: String
    let version: String
    let bundleIdentifier: String
    let originKind: String
}

/// Publishes non-sensitive Library metadata to system Spotlight search.
@MainActor
enum LibrarySpotlightIndexer {
    nonisolated static let domainIdentifier = "com.kagistore.library"
    private static let indexedIdentifiersKey = "spotlight.library.indexedIdentifiers.v1"

    static func index(_ apps: [StoredLibraryApp]) async {
        let snapshots = apps.map { app in
            LibrarySpotlightSnapshot(
                identifier: "library-\(app.id.uuidString)",
                title: app.name,
                version: app.version,
                bundleIdentifier: app.bundleIdentifier,
                originKind: app.originKind
            )
        }
        let desiredIdentifiers = Set(snapshots.map(\.identifier))
        let storedIdentifiers = UserDefaults.standard.stringArray(forKey: indexedIdentifiersKey)
        let indexedIdentifiers = Set(storedIdentifiers ?? [])
        let removedIdentifiers = indexedIdentifiers.subtracting(desiredIdentifiers).sorted()

        do {
            if storedIdentifiers == nil {
                try await deleteSearchableItems(withDomainIdentifiers: [domainIdentifier])
            }
            if !snapshots.isEmpty {
                try await indexSnapshots(snapshots)
            }
            if !removedIdentifiers.isEmpty {
                try await deleteSearchableItems(withIdentifiers: removedIdentifiers)
            }
            UserDefaults.standard.set(desiredIdentifiers.sorted(), forKey: indexedIdentifiersKey)
        } catch {
            Logger(subsystem: "com.kagistore.app", category: "spotlight")
                .error("Could not synchronize Library search results: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// CoreSpotlight values are created and consumed in this nonisolated async context.
    /// Only immutable, Sendable metadata crosses from the main-actor SwiftData query.
    private nonisolated static func indexSnapshots(_ snapshots: [LibrarySpotlightSnapshot]) async throws {
        let items = snapshots.map { snapshot in
            let attributes = CSSearchableItemAttributeSet(contentType: .application)
            attributes.title = snapshot.title
            attributes.displayName = snapshot.title
            attributes.contentDescription =
                "\(snapshot.version) · \(snapshot.bundleIdentifier) · \(snapshot.originKind.capitalized)"
            attributes.keywords = [snapshot.bundleIdentifier, snapshot.version, snapshot.originKind]
            let item = CSSearchableItem(
                uniqueIdentifier: snapshot.identifier,
                domainIdentifier: domainIdentifier,
                attributeSet: attributes
            )
            item.expirationDate = .distantFuture
            return item
        }
        try await indexSearchableItems(items)
    }

    /// Keeps CoreSpotlight completion callbacks independent of the caller's actor context.
    private nonisolated static func indexSearchableItems(_ items: [CSSearchableItem]) async throws {
        let index = CSSearchableIndex.default()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            index.indexSearchableItems(items) { @Sendable error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: ())
                }
            }
        }
    }

    private nonisolated static func deleteSearchableItems(withIdentifiers identifiers: [String]) async throws {
        let index = CSSearchableIndex.default()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            index.deleteSearchableItems(withIdentifiers: identifiers) { @Sendable error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: ())
                }
            }
        }
    }

    private nonisolated static func deleteSearchableItems(withDomainIdentifiers identifiers: [String]) async throws {
        let index = CSSearchableIndex.default()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            index.deleteSearchableItems(withDomainIdentifiers: identifiers) { @Sendable error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: ())
                }
            }
        }
    }

    static func clearAll() async {
        do {
            try await deleteSearchableItems(withDomainIdentifiers: [domainIdentifier])
            UserDefaults.standard.removeObject(forKey: indexedIdentifiersKey)
        } catch {
            Logger(subsystem: "com.kagistore.app", category: "spotlight")
                .error("Could not clear Library search results: \(error.localizedDescription, privacy: .public)")
        }
    }

}
