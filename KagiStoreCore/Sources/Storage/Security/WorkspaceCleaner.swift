// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Prevents user-triggered space reclamation while signing or installation jobs are active.
public enum FreeSpaceCleanupPolicy {
    public static func mayRun(activeSigningOperationCount: Int) -> Bool {
        activeSigningOperationCount == 0
    }
}

/// Periodic cleaner for staged archives, inspection scratch space, and abandoned temporary files.
/// Its immutable settings and `FileManager` operations are safe to use across actors.
public struct WorkspaceCleaner: @unchecked Sendable {
    /// Subdirectories of `tmp/` owned by KagiStore inspection and staging flows.
    public static let ownedTemporaryPrefixes = [
        "KagiInspect-",
        "KagiVaultScan-",
        "KagiDebMeta-",
        "KagiDebInspect-",
        "KagiVaultExport-",
        "KagiStore-"
    ]

    public struct TemporaryWorkspaceMetrics: Sendable, Equatable {
        public let itemCount: Int
        public let byteCount: Int64

        public init(itemCount: Int, byteCount: Int64) {
            self.itemCount = itemCount
            self.byteCount = byteCount
        }
    }

    public struct Report: Sendable, Equatable {
        public var removedCount: Int
        public var reclaimedBytes: Int64
        public var failures: [String]

        public init(removedCount: Int = 0, reclaimedBytes: Int64 = 0, failures: [String] = []) {
            self.removedCount = removedCount
            self.reclaimedBytes = reclaimedBytes
            self.failures = failures
        }

        public var summary: String {
            let formatted = ByteCountFormatter.string(fromByteCount: reclaimedBytes, countStyle: .file)
            return "Removed \(removedCount) temporary item(s) and reclaimed \(formatted)."
        }
    }

    private let fileManager: FileManager
    private let temporaryDirectory: URL
    private let minimumAge: TimeInterval

    public init(
        fileManager: FileManager = .default,
        temporaryDirectory: URL? = nil,
        minimumAge: TimeInterval = 6 * 3_600
    ) {
        self.fileManager = fileManager
        self.temporaryDirectory = temporaryDirectory ?? fileManager.temporaryDirectory
        self.minimumAge = minimumAge
    }

    /// Measures KagiStore-owned scratch items without changing the temporary workspace.
    public func temporaryWorkspaceMetrics(now: Date = .now) -> TemporaryWorkspaceMetrics {
        guard let entries = try? fileManager.contentsOfDirectory(
            at: temporaryDirectory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return TemporaryWorkspaceMetrics(itemCount: 0, byteCount: 0)
        }
        let owned = entries.filter { entry in
            guard Self.ownedTemporaryPrefixes.contains(where: { entry.lastPathComponent.hasPrefix($0) }) else {
                return false
            }
            let modified = (try? entry.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? .distantPast
            return now.timeIntervalSince(modified) >= minimumAge
        }
        let total = owned.reduce(Int64(0)) { $0 + Self.byteCount(at: $1, fileManager: fileManager) }
        return TemporaryWorkspaceMetrics(itemCount: owned.count, byteCount: total)
    }

    /// Deletes aged KagiStore scratch entries, retaining any directory that contains active work.
    public func cleanTemporaryWorkspace(now: Date = .now, protecting activeFiles: Set<URL> = []) -> Report {
        var report = Report()
        guard let entries = try? fileManager.contentsOfDirectory(
            at: temporaryDirectory,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return report
        }
        let protectedPaths = activeFiles.map { $0.standardizedFileURL.resolvingSymlinksInPath().path }
        for entry in entries {
            let name = entry.lastPathComponent
            guard Self.ownedTemporaryPrefixes.contains(where: { name.hasPrefix($0) }),
                  !Self.containsProtectedPath(entry, protectedPaths: protectedPaths) else { continue }
            let values = try? entry.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey])
            if let modified = values?.contentModificationDate, now.timeIntervalSince(modified) < minimumAge {
                continue
            }
            let size = Self.byteCount(at: entry, fileManager: fileManager)
            do {
                try fileManager.removeItem(at: entry)
                report.removedCount += 1
                report.reclaimedBytes += size
            } catch {
                report.failures.append(name)
            }
        }
        return report
    }

    /// Removes every scratch entry regardless of age, used by the Diagnostics console.
    public func purgeTemporaryWorkspace() -> Report {
        cleanTemporaryWorkspace(now: .distantFuture)
    }

    /// Deletes staging folders left behind by a previous inspection interrupted mid-run.
    public func cleanInspectionArtifacts(in directory: URL) -> Report {
        var report = Report()
        guard let entries = try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else {
            return report
        }
        for entry in entries where entry.pathExtension.lowercased() == "ipa" {
            guard let attributes = try? fileManager.attributesOfItem(atPath: entry.path),
                  let modified = attributes[.modificationDate] as? Date,
                  Date.now.timeIntervalSince(modified) > 30 * 86_400 else { continue }
            do {
                try fileManager.removeItem(at: entry)
                report.removedCount += 1
            } catch {
                report.failures.append(entry.lastPathComponent)
            }
        }
        return report
    }

    private static func containsProtectedPath(_ entry: URL, protectedPaths: [String]) -> Bool {
        let entryPath = entry.standardizedFileURL.resolvingSymlinksInPath().path
        return protectedPaths.contains { path in
            path == entryPath || path.hasPrefix(entryPath + "/")
        }
    }

    static func byteCount(at url: URL, fileManager: FileManager) -> Int64 {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
        if values?.isDirectory != true {
            return Int64(values?.fileSize ?? 0)
        }
        guard let enumerator = fileManager.enumerator(at: url,
            includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey]) else {
            return 0
        }
        var total: Int64 = 0
        for case let child as URL in enumerator {
            let childValues = try? child.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
            if childValues?.isDirectory != true {
                total += Int64(childValues?.fileSize ?? 0)
            }
        }
        return total
    }
}
