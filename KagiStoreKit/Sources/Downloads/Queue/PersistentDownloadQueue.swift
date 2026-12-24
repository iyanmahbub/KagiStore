//
//  PersistentDownloadQueue.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Versioned, bounded, atomic metadata for interrupted downloads. Retrieval URLs
/// containing query, fragment, or embedded credentials are deliberately omitted:
/// these commonly carry short-lived secrets and cannot be safely replayed.
public final class PersistentDownloadQueue: @unchecked Sendable {
    public struct Record: Codable, Sendable {
        public let request: DownloadRequest
        public let createdAt: Date
        public var updatedAt: Date
        public var receivedBytes: Int64
        public var expectedBytes: Int64?
        /// SHA-256 of the exact checkpointed partial, present only when one
        /// was fully read and matched the recorded byte count.
        public var partialDigest: String?
        public var validatorKind: String?
        public var validatorValue: String?
        public var state: String
        public var failureClassification: String?
        public var retries: Int

        public init(request: DownloadRequest, createdAt: Date = Date(), updatedAt: Date = Date(),
                    receivedBytes: Int64 = 0, expectedBytes: Int64? = nil,
                    partialDigest: String? = nil,
                    validatorKind: String? = nil, validatorValue: String? = nil,
                    state: String = "queued", failureClassification: String? = nil,
                    retries: Int = 0) {
            self.request = request
            self.createdAt = createdAt
            self.updatedAt = updatedAt
            self.receivedBytes = receivedBytes
            self.expectedBytes = expectedBytes
            self.partialDigest = partialDigest
            self.validatorKind = validatorKind
            self.validatorValue = validatorValue
            self.state = state
            self.failureClassification = failureClassification
            self.retries = retries
        }
    }

    private struct Envelope: Codable {
        let version: Int
        let records: [Record]
    }
    private let url: URL
    private let lock = NSLock()
    private let maximumRecords = 256
    private let maximumBytes = 1_048_576

    public init(fileURL: URL) { self.url = fileURL }

    /// Invalid/unsupported metadata is ignored without modifying it or touching
    /// package files. This is intentionally non-throwing at startup.
    public func load() -> [Record] {
        lock.lock(); defer { lock.unlock() }
        guard let values = try? url.resourceValues(forKeys: [
                  .fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey,
              ]),
              values.isRegularFile == true, values.isSymbolicLink != true,
              (values.fileSize ?? 0) <= maximumBytes,
              let data = try? Data(contentsOf: url),
              let envelope = try? JSONDecoder().decode(Envelope.self, from: data),
              envelope.version == 1, envelope.records.count <= maximumRecords else { return [] }
        var seen = Set<UUID>()
        return envelope.records.filter { Self.valid($0) && seen.insert($0.request.id).inserted }
    }

    /// Atomically replace the queue; on encoding or I/O failure the prior file
    /// remains intact. Records with potentially secret retrieval URLs are omitted.
    public func save(_ records: [Record]) throws {
        lock.lock(); defer { lock.unlock() }
        var seen = Set<UUID>()
        let unique = records.filter { Self.valid($0) && seen.insert($0.request.id).inserted }
            .sorted { $0.updatedAt < $1.updatedAt }
        let safe = Array(unique.suffix(maximumRecords))
        let data = try JSONEncoder().encode(Envelope(version: 1, records: safe))
        guard data.count <= maximumBytes else {
            throw CocoaError(.fileWriteOutOfSpace)
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.synchronize()
    }

    private static func valid(_ record: Record) -> Bool {
        let request = record.request
        guard request.url.scheme?.lowercased() == "https", request.url.host != nil,
              request.url.user == nil, request.url.password == nil,
              request.url.query == nil, request.url.fragment == nil,
              !request.url.pathComponents.contains(where: { component in
                  let lower = component.lowercased()
                  return ["token", "signature", "secret", "auth", "credential"].contains(where: { lower.contains($0) })
                      || component.utf8.count > 96
              }),
              request.expectedChecksum.map({ $0.count == 64 && $0.allSatisfy({ $0.isHexDigit }) }) ?? true,
              request.releaseChannel.map({ $0.utf8.count <= 64 }) ?? true,
              request.expectedBundleIdentifier.map({ !$0.isEmpty && $0.utf8.count <= 256 }) ?? true,
              request.expectedVersion.map({ !$0.isEmpty && $0.utf8.count <= 128 }) ?? true,
              (request.expectedBundleIdentifier == nil) == (request.expectedVersion == nil),
              request.expectedVersion.map({ expected in
                  request.sourceProvenance?.version == expected
              }) ?? true,
              request.sourceProvenance.map({
                  $0.feedID.absoluteString.utf8.count <= 2048
                      && $0.appRecordID.utf8.count <= 256
                      && $0.version.utf8.count <= 128
                      && $0.linkID.utf8.count <= 256
              }) ?? true,
              request.expectedSize.map({ $0 >= 0 }) ?? true,
              record.receivedBytes >= 0,
              record.expectedBytes.map({ $0 >= 0 && record.receivedBytes <= $0 }) ?? true,
              ["queued", "running", "paused", "verifying", "completed", "failed", "cancelled"].contains(record.state),
              record.failureClassification.map({ ["transfer-failed", "user-cancelled", "completed"].contains($0) }) ?? true,
              record.retries >= 0, record.retries <= 10,
              record.partialDigest.map({ $0.count == 64 && $0.allSatisfy({ $0.isHexDigit }) }) ?? true,
              record.validatorValue.map({ !$0.isEmpty && $0.utf8.count <= 512 }) ?? true,
              record.validatorKind == nil || ["etag", "last-modified"].contains(record.validatorKind!),
              request.destination.isFileURL, request.destination.path.count <= 4096,
              request.suggestedName.utf8.count <= 255,
              (request.displayTitle?.utf8.count ?? 0) <= 512 else { return false }
        return true
    }
}
