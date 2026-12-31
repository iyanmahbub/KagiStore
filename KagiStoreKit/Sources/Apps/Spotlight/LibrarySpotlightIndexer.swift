//
//  LibrarySpotlightIndexer.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

#if canImport(CoreSpotlight)
    import CoreSpotlight
#endif

/// Mirrors the library into Spotlight so an installed app can be found from the
/// system search field.
///
/// Only what the library already shows is indexed — name, bundle identifier and
/// version — and every item is tagged with this app's domain so a rebuild can
/// remove its own items without touching anything else on the device. Indexing is
/// opt-in: a phone whose owner has not asked for it does not get a search index
/// built behind their back.
public enum LibrarySpotlightIndexer {
    /// The domain every item this app writes belongs to.
    public static let domainIdentifier = "com.kagistore.library"
    /// The activity type a Spotlight result carries, which the app's router reads.
    public static let activityType = "com.kagistore.library.app"

    /// One row to index.
    public struct Item: Sendable, Equatable {
        public let bundleIdentifier: String
        public let name: String
        public let version: String?
        public let keywords: [String]

        public init(bundleIdentifier: String, name: String, version: String?, keywords: [String] = []) {
            self.bundleIdentifier = bundleIdentifier
            self.name = name
            self.version = version
            self.keywords = keywords
        }
    }

    /// What a sync did, so a caller can say so rather than guess.
    public struct Summary: Sendable, Equatable {
        public let indexed: Int
        public let skippedReason: String?
        public init(indexed: Int, skippedReason: String? = nil) {
            self.indexed = indexed
            self.skippedReason = skippedReason
        }
    }

    /// Replaces this app's Spotlight items with `items`.
    ///
    /// - Parameter enabled: the user's choice. When it is off, the existing items
    ///   are removed instead of being left stale.
    @discardableResult
    public static func sync(_ items: [Item], enabled: Bool) async -> Summary {
        #if canImport(CoreSpotlight)
            let index = CSSearchableIndex.default()
            guard enabled else {
                await deleteAll()
                return Summary(indexed: 0, skippedReason: "Spotlight indexing is off.")
            }
            guard !items.isEmpty else {
                await deleteAll()
                return Summary(indexed: 0)
            }
            let searchable = items.prefix(2_000).map { item in
                let attributes = CSSearchableItemAttributeSet(contentType: .application)
                attributes.title = item.name
                attributes.contentDescription =
                    item.version.map { "\(item.name) \($0)" } ?? item.name
                attributes.identifier = item.bundleIdentifier
                attributes.keywords =
                    [item.bundleIdentifier, "KagiStore"] + (item.version.map { [$0] } ?? [])
                    + item.keywords
                attributes.relatedUniqueIdentifier = item.bundleIdentifier
                return CSSearchableItem(
                    uniqueIdentifier: "\(domainIdentifier).\(item.bundleIdentifier)",
                    domainIdentifier: domainIdentifier,
                    attributeSet: attributes)
            }
            do {
                try await index.indexSearchableItems(searchable)
                return Summary(indexed: searchable.count)
            } catch {
                return Summary(indexed: 0, skippedReason: error.localizedDescription)
            }
        #else
            _ = items
            _ = enabled
            return Summary(indexed: 0, skippedReason: "Spotlight is not available on this platform.")
        #endif
    }

    /// Removes every item this app indexed.
    public static func deleteAll() async {
        #if canImport(CoreSpotlight)
            let index = CSSearchableIndex.default()
            await withCheckedContinuation { continuation in
                index.deleteSearchableItems(withDomainIdentifiers: [domainIdentifier]) { _ in
                    continuation.resume()
                }
            }
        #endif
    }

    /// The bundle identifier a Spotlight activity refers to, when it refers to one
    /// of this app's items. Anything else returns `nil`, so another app's result
    /// cannot be mistaken for a library app.
    public static func bundleIdentifier(fromActivityUserInfo userInfo: [AnyHashable: Any]?) -> String? {
        #if canImport(CoreSpotlight)
            guard let identifier = userInfo?[CSSearchableItemActivityIdentifier] as? String,
                identifier.hasPrefix(domainIdentifier + ".")
            else { return nil }
            return String(identifier.dropFirst(domainIdentifier.count + 1))
        #else
            _ = userInfo
            return nil
        #endif
    }
}
