//
//  TemporaryArtifactCleaner.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// A bounded cleanup result for app-owned temporary workspaces.
public struct TemporaryArtifactCleanupReport: Equatable, Sendable {
    public let removedCount: Int
    public let removedBytes: Int64

    public init(removedCount: Int, removedBytes: Int64) {
        self.removedCount = removedCount
        self.removedBytes = removedBytes
    }
}

/// Removes only stale, app-named temporary artifacts. Persistent workspace
/// content (Downloads, Imports, Exports, Library packages) is never eligible.
/// Symlinks are skipped, and an active path can be explicitly protected.
public enum TemporaryArtifactCleaner {
    private static let ownedPrefixes = [
        "KagiLibraryZIP-", "KagiZip-", "KagiStore-inject-",
        "KagiStore-standard-", "KagiStore-native-",
    ]

    public enum CleanupError: Error, Equatable {
        case invalidDirectory
        case invalidAge
    }

    public static func removeStaleArtifacts(
        in temporaryDirectory: URL = FileManager.default.temporaryDirectory,
        olderThan age: TimeInterval,
        now: Date = Date(),
        preserving activePaths: Set<URL> = [],
        fileManager: FileManager = .default
    ) throws -> TemporaryArtifactCleanupReport {
        guard temporaryDirectory.isFileURL else { throw CleanupError.invalidDirectory }
        guard age >= 0 else { throw CleanupError.invalidAge }
        let root = temporaryDirectory.standardizedFileURL.resolvingSymlinksInPath()
        let systemTemporaryRoot = fileManager.temporaryDirectory
            .standardizedFileURL.resolvingSymlinksInPath()
        guard
            root.path == systemTemporaryRoot.path
                || root.path.hasPrefix(systemTemporaryRoot.path + "/")
        else {
            throw CleanupError.invalidDirectory
        }
        guard fileManager.fileExists(atPath: root.path) else {
            return TemporaryArtifactCleanupReport(removedCount: 0, removedBytes: 0)
        }

        let protectedPaths = activePaths.map {
            $0.standardizedFileURL.resolvingSymlinksInPath().path
        }
        let cutoff = now.addingTimeInterval(-age)
        let children = try fileManager.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [
                .isSymbolicLinkKey, .contentModificationDateKey,
                .fileSizeKey, .isDirectoryKey,
            ],
            options: [.skipsHiddenFiles])
        var removedCount = 0
        var removedBytes: Int64 = 0

        for child in children {
            guard ownedPrefixes.contains(where: { child.lastPathComponent.hasPrefix($0) }) else {
                continue
            }
            let values = try child.resourceValues(forKeys: [
                .isSymbolicLinkKey, .contentModificationDateKey, .fileSizeKey,
                .isDirectoryKey,
            ])
            guard values.isSymbolicLink != true,
                let modified = values.contentModificationDate,
                modified < cutoff
            else { continue }

            let path = child.standardizedFileURL.resolvingSymlinksInPath().path
            let protectsCandidate = protectedPaths.contains { protected in
                protected == path || protected.hasPrefix(path + "/")
            }
            guard !protectsCandidate else { continue }

            let byteCount = Int64(values.fileSize ?? 0)
            try fileManager.removeItem(at: child)
            removedCount += 1
            removedBytes += max(0, byteCount)
        }

        return TemporaryArtifactCleanupReport(
            removedCount: removedCount,
            removedBytes: removedBytes)
    }
}
