//
//  SourceFeedAdapter.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// The feed shapes this project reads. A format outside this list is an error, not an
/// opportunity to guess: a feed that half-parses gets half-imported.
public enum SourceFeedFormat: String, Codable, Sendable, Hashable, CaseIterable {
    /// The structured source document with apps and versions.
    case sourceJSON = "source-json"
    /// A property-list feed, read for the same fields.
    case sourcePlist = "source-plist"
    /// A single-app descriptor, refreshed like a feed of one.
    case appDescriptor = "app-descriptor"
}

/// What a refresh produced, so a caller can persist a cache honestly.
public struct SourceFeedResponse: Codable, Sendable, Hashable {
    public let data: Data
    /// The validator to send next time. `nil` means the feed offered none and the cache
    /// must be replaced rather than revalidated.
    public let entityTag: String?
    /// True when the server answered that nothing changed and `data` came from cache.
    public let notModified: Bool
    public let fetchedAt: Date

    public init(data: Data, entityTag: String?, notModified: Bool, fetchedAt: Date) {
        self.data = data
        self.entityTag = entityTag
        self.notModified = notModified
        self.fetchedAt = fetchedAt
    }
}

/// A storefront or refresh source behind one protocol.
///
/// Refresh is where a feed earns trust: the adapter fetches, the parser decides, and the
/// caller stores what it validated. An adapter never reports a feed as current because the
/// request succeeded, and never merges a partial parse.
public protocol SourceFeedAdapter: Sendable {
    /// The feed's own identity — the URL it was configured with.
    var identifier: URL { get }
    var format: SourceFeedFormat { get }

    /// Fetch the feed, revalidating with `entityTag` when the source supports it.
    func refresh(entityTag: String?) async throws -> SourceFeedResponse
}

/// Failures a feed can produce, named so a screen can explain them.
public enum SourceFeedError: Error, LocalizedError, Sendable, Equatable {
    case unsupportedFormat(SourceFeedFormat)
    case unreadableDocument(String)
    case emptyFeed
    case unusableResponse(String)

    public var errorDescription: String? {
        switch self {
        case let .unsupportedFormat(format):
            "\(format.rawValue) is not a feed this build reads."
        case let .unreadableDocument(reason):
            "The feed could not be parsed: \(reason)"
        case .emptyFeed:
            "The feed parsed but lists no apps, so nothing was imported."
        case let .unusableResponse(reason):
            "The server's response cannot be used: \(reason)"
        }
    }
}
