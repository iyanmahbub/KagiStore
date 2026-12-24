//
//  SigningOutput.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Commits a signed package only after every verifier has accepted its
/// staged bytes. A failed signing run never truncates an existing output.
enum SigningOutput {
    enum TransactionError: LocalizedError {
        case stagingCleanupFailed(operation: String, cleanup: String, artifactURL: URL)

        var recoveryArtifactURL: URL? {
            guard case .stagingCleanupFailed(_, _, let artifactURL) = self else { return nil }
            return artifactURL
        }

        var errorDescription: String? {
            switch self {
            case .stagingCleanupFailed(let operation, let cleanup, let artifactURL):
                return "Signing failed (\(operation)); staged cleanup failed (\(cleanup)). Recoverable staged artifact remains at \(artifactURL.path)."
            }
        }
    }

    static func stagingURL(for destination: URL) -> URL {
        destination.deletingLastPathComponent()
            .appendingPathComponent(".kagistore-signed-\(UUID().uuidString).ipa")
    }

    /// Produces and fully verifies a sibling temporary package, then performs
    /// the single destination-changing operation. Failures before replacement
    /// preserve an existing destination; cleanup errors are surfaced rather
    /// than hidden. The injectable operations exist for deterministic failure
    /// tests and do not alter the production defaults.
    static func stageAndCommit(
        to destination: URL,
        produceAndVerify: (URL) async throws -> Void,
        replace: ((URL, URL) throws -> Void)? = nil,
        removeStaged: ((URL) throws -> Void)? = nil
    ) async throws {
        let staged = stagingURL(for: destination)
        do {
            try await produceAndVerify(staged)
            try Task.checkCancellation()
            if let replace {
                try replace(staged, destination)
            } else {
                try commit(staged, to: destination)
            }
        } catch {
            let operationError = error
            if FileManager.default.fileExists(atPath: staged.path) {
                do {
                    if let removeStaged {
                        try removeStaged(staged)
                    } else {
                        try FileManager.default.removeItem(at: staged)
                    }
                } catch {
                    throw TransactionError.stagingCleanupFailed(
                        operation: operationError.localizedDescription,
                        cleanup: error.localizedDescription,
                        artifactURL: staged)
                }
            }
            throw operationError
        }
    }

    static func commit(_ staged: URL, to destination: URL) throws {
        let manager = FileManager.default
        try manager.createDirectory(
            at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        if manager.fileExists(atPath: destination.path) {
            _ = try manager.replaceItemAt(destination, withItemAt: staged)
        } else {
            try manager.moveItem(at: staged, to: destination)
        }
    }
}
