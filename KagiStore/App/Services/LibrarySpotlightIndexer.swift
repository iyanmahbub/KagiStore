// Copyright (c) KagiStore. All rights reserved.

import CoreSpotlight
import Storage
import UniformTypeIdentifiers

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
        guard !snapshots.isEmpty else { return }
        await indexSnapshots(snapshots)
    }

    /// CoreSpotlight values are created and consumed in this nonisolated async context.
    /// Only immutable, Sendable metadata crosses from the main-actor SwiftData query.
    private nonisolated static func indexSnapshots(_ snapshots: [LibrarySpotlightSnapshot]) async {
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
        do {
            try await CSSearchableIndex.default().indexSearchableItems(items)
        } catch {
            // Spotlight indexing is best-effort; sideloaded builds must not fail imports
            // when CoreSpotlight rejects or throttles an indexing request.
        }
    }

    nonisolated static func clearAll() async {
        do {
            try await CSSearchableIndex.default().deleteSearchableItems(
                withDomainIdentifiers: [domainIdentifier]
            )
        } catch {
            // A later disabled-state refresh retries this cleanup.
        }
    }

    static func remove(_ app: StoredLibraryApp) async {
        await deleteItems(withIdentifiers: ["library-\(app.id.uuidString)"])
    }

    private nonisolated static func deleteItems(withIdentifiers identifiers: [String]) async {
        do {
            try await CSSearchableIndex.default().deleteSearchableItems(withIdentifiers: identifiers)
        } catch {
            // Index cleanup can be retried during the next full rebuild.
        }
    }
}
