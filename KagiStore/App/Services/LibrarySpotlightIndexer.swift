// Copyright (c) KagiStore. All rights reserved.

import CoreSpotlight
import Storage
import UniformTypeIdentifiers

/// Publishes non-sensitive Library metadata to system Spotlight search.
@MainActor
enum LibrarySpotlightIndexer {
    static let domainIdentifier = "com.kagistore.library"

    static func index(_ apps: [StoredLibraryApp]) async {
        let items = apps.map { app in
            let attributes = CSSearchableItemAttributeSet(contentType: .application)
            attributes.title = app.name
            attributes.displayName = app.name
            attributes.contentDescription = "\(app.version) · \(app.bundleIdentifier) · \(app.originKind.capitalized)"
            attributes.keywords = [app.bundleIdentifier, app.version, app.originKind]
            let item = CSSearchableItem(
                uniqueIdentifier: "library-\(app.id.uuidString)",
                domainIdentifier: domainIdentifier,
                attributeSet: attributes
            )
            item.expirationDate = .distantFuture
            return item
        }
        guard !items.isEmpty else { return }
        await withCheckedContinuation { continuation in
            CSSearchableIndex.default().indexSearchableItems(items) { _ in
                continuation.resume()
            }
        }
    }

    static func clearAll() async {
        do {
            try await CSSearchableIndex.default().deleteSearchableItems(
                withDomainIdentifiers: [domainIdentifier]
            )
        } catch {
            // A later disabled-state refresh retries this cleanup.
        }
    }

    static func remove(_ app: StoredLibraryApp) async {
        do {
            try await CSSearchableIndex.default().deleteSearchableItems(
                withIdentifiers: ["library-\(app.id.uuidString)"]
            )
        } catch {
            // Index cleanup can be retried during the next full rebuild.
        }
    }
}
