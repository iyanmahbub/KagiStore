//
//  ArtifactDigest.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import CryptoKit
import Foundation

/// Errors raised while measuring a package file.
public enum ArtifactDigestError: Error, Equatable, Sendable {
    case notRegularFile
}

/// Shared content-digest primitives used by inspection, signing and delivery.
///
/// Keeping file hashing outside the installation pipeline prevents signing and
/// inspection from depending on installation orchestration.
public enum ArtifactDigest {
    /// Streams a file into SHA-256 without loading the complete package into memory.
    public static func sha256(at url: URL) throws -> String {
        guard url.isFileURL,
            let values = try? url.resourceValues(
                forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
            values.isRegularFile == true, values.isSymbolicLink != true
        else {
            throw ArtifactDigestError.notRegularFile
        }

        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Computes SHA-256 for an in-memory value.
    public static func sha256(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
