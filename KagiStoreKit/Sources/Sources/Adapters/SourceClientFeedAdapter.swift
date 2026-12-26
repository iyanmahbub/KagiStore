//
//  SourceClientFeedAdapter.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// The concrete feed adapter, built on the client that already owns conditional requests,
/// the on-disk cache and per-URL coalescing.
///
/// Nothing about freshness is assumed: the response reports whether the cache is older than
/// the request that just ran, which is how a 304 or an offline fallback surfaces as
/// `notModified`, and the body is refused when it exceeds the document bound the client
/// applies. A feed that arrives in pieces is not a feed.
public struct SourceClientFeedAdapter: SourceFeedAdapter {
    public let identifier: URL
    public let format: SourceFeedFormat
    /// The largest body this adapter accepts, matching the client's own bound.
    public let maximumByteCount: Int

    private let client: SourceClient
    private let record: SourceRecord

    public init(
        client: SourceClient,
        record: SourceRecord,
        format: SourceFeedFormat = .sourceJSON,
        maximumByteCount: Int = SourceJSONDocumentSafety.maximumByteCount
    ) {
        self.client = client
        self.record = record
        self.identifier = record.feedURL
        self.format = format
        self.maximumByteCount = maximumByteCount
    }

    public func refresh(entityTag: String?) async throws -> SourceFeedResponse {
        let startedAt = Date()
        // The client is the only network path: it revalidates with the stored ETag, coalesces
        // concurrent refreshes of the same URL and writes the cache on a 200.
        _ = try await client.fetchWithStatus(record, allowCacheFallback: true)
        guard let entry = client.cachedFeed(for: record.feedURL) else {
            throw SourceFeedError.unusableResponse("the client kept no cache entry after the fetch")
        }
        guard entry.body.count <= maximumByteCount else {
            throw SourceFeedError.unusableResponse(
                "the feed body is \(entry.body.count) bytes, above the \(maximumByteCount) bound")
        }
        // An entry older than this request means the server answered "unchanged", or the
        // client fell back to the cache. Either way nothing new arrived.
        let notModified = entry.fetchedAt < startedAt
        return SourceFeedResponse(
            data: entry.body,
            entityTag: entry.etag,
            notModified: notModified,
            fetchedAt: entry.fetchedAt)
    }
}
