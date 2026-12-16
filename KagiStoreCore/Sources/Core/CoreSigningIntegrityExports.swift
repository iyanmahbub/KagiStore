// Copyright (c) KagiStore. All rights reserved.

import CryptoKit
import Foundation
import KagiCoreC

/// Hashes bundle resources deterministically without importing the Standard or Native targets.
public enum CodeResourcesHasher {
    public struct FileDigest: Sendable, Equatable {
        public let relativePath: String
        public let sha256: Data
        public var base64: String { sha256.base64EncodedString() }
    }

    public static func hashFiles(
        under root: URL,
        relativePaths: [String],
        maximumConcurrentFiles: Int = 4
    ) async throws -> [FileDigest] {
        guard maximumConcurrentFiles > 0 else { throw CocoaError(.fileReadInvalidFileName) }
        return try relativePaths.sorted().map { relative in
            guard !relative.hasPrefix("/"),
                  !relative.split(separator: "/").contains(".."),
                  !relative.isEmpty else { throw CocoaError(.fileReadInvalidFileName) }
            let url = root.appendingPathComponent(relative).standardizedFileURL
            let data = try Data(contentsOf: url, options: [.mappedIfSafe])
            return FileDigest(relativePath: relative, sha256: Data(SHA256.hash(data: data)))
        }
    }
}

/// Structural post-sign verification for the archive and all nested code bundles.
public enum CoreSigningIntegrityVerifier {
    public enum VerificationError: Error, Equatable, Sendable {
        case invalidArchive
        case missingApplication
        case invalidSignedCode(String)
    }

    public static func verifyIPA(at archiveURL: URL) async throws {
        let work = FileManager.default.temporaryDirectory
            .appendingPathComponent("kagi-core-verify-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let status = archiveURL.path.withCString { path in
            work.path.withCString { destination in kagi_core_unzip(path, destination, nil, nil) }
        }
        guard status == 0 else { throw VerificationError.invalidArchive }
        let payload = work.appendingPathComponent("Payload", isDirectory: true)
        let apps = (try? FileManager.default.contentsOfDirectory(at: payload, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        guard let app = apps.first(where: { $0.pathExtension == "app" }) else {
            throw VerificationError.missingApplication
        }
        let verifyStatus = app.path.withCString { kagi_core_verify_signed_app($0) }
        guard verifyStatus == 0 else { throw VerificationError.invalidSignedCode(String(cString: kagi_core_last_error())) }
    }
}
