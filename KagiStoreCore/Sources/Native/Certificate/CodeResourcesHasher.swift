// Copyright (c) KagiStore. All rights reserved.

import CryptoKit
import Foundation

/// File-backed SHA-256 hashing with a bounded number of concurrent workers.
public enum CodeResourcesHasher {
    public struct Digest: Sendable, Equatable {
        public let relativePath: String
        public let sha256: Data

        public var base64: String { sha256.base64EncodedString() }

        public init(relativePath: String, sha256: Data) {
            self.relativePath = relativePath
            self.sha256 = sha256
        }
    }

    private struct WorkItem: Sendable {
        let url: URL
        let relativePath: String
    }

    public static func hashFiles(
        under root: URL,
        relativePaths: [String],
        maximumConcurrentFiles: Int = ProcessInfo.processInfo.activeProcessorCount
    ) async throws -> [Digest] {
        let concurrency = max(1, maximumConcurrentFiles)
        let work = try relativePaths.map { path -> WorkItem in
            guard !path.hasPrefix("/"),
                  !path.split(separator: "/").contains("..") else {
                throw CocoaError(.fileReadInvalidFileName)
            }
            let url = path.split(separator: "/").reduce(root.standardizedFileURL) {
                $0.appendingPathComponent(String($1))
            }.standardizedFileURL
            let resolvedURL = url.resolvingSymlinksInPath().standardizedFileURL
            guard resolvedURL.path.hasPrefix(root.standardizedFileURL.path + "/"),
                  let attributes = try? FileManager.default.attributesOfItem(atPath: resolvedURL.path),
                  (attributes[.type] as? FileAttributeType) == .typeRegular else {
                throw CocoaError(.fileReadInvalidFileName)
            }
            return WorkItem(url: resolvedURL, relativePath: path)
        }

        return try await withThrowingTaskGroup(of: Digest.self) { group in
            var nextIndex = 0
            let initialCount = min(concurrency, work.count)
            for _ in 0..<initialCount {
                let item = work[nextIndex]
                nextIndex += 1
                group.addTask { try hash(item) }
            }

            var results: [Digest] = []
            results.reserveCapacity(work.count)
            while let digest = try await group.next() {
                results.append(digest)
                if nextIndex < work.count {
                    let item = work[nextIndex]
                    nextIndex += 1
                    group.addTask { try hash(item) }
                }
            }
            return results.sorted { $0.relativePath < $1.relativePath }
        }
    }

    private static func hash(_ item: WorkItem) throws -> Digest {
        let handle = try FileHandle(forReadingFrom: item.url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return Digest(relativePath: item.relativePath, sha256: Data(hasher.finalize()))
    }
}
