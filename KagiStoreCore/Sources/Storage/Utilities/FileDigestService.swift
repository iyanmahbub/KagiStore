// Copyright (c) KagiStore. All rights reserved.

import CryptoKit
import Foundation

/// Streaming file checksum record suitable for sharing across concurrency boundaries.
public struct FileDigestRecord: Sendable, Equatable {
    public let fileName: String
    public let byteCount: Int64
    public let sha256: String
    public let md5: String

    public init(fileName: String, byteCount: Int64, sha256: String, md5: String) {
        self.fileName = fileName
        self.byteCount = byteCount
        self.sha256 = sha256
        self.md5 = md5
    }
}

/// Calculates SHA-256 and MD5 in one bounded-memory pass over a local file.
public enum FileDigestService {
    public static func digest(at fileURL: URL, chunkSize: Int = 1_048_576) throws -> FileDigestRecord {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var sha256 = SHA256()
        var md5 = Insecure.MD5()
        while let chunk = try handle.read(upToCount: max(1, chunkSize)), !chunk.isEmpty {
            sha256.update(data: chunk)
            md5.update(data: chunk)
        }
        let values = try fileURL.resourceValues(forKeys: [.fileSizeKey])
        return FileDigestRecord(
            fileName: fileURL.lastPathComponent,
            byteCount: Int64(values.fileSize ?? 0),
            sha256: Self.hex(sha256.finalize()),
            md5: Self.hex(md5.finalize())
        )
    }

    private static func hex<Digest: Sequence>(_ digest: Digest) -> String where Digest.Element == UInt8 {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}
