// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Byte and file counts reported by the storage cleaner.
public struct StorageMetrics: Sendable, Equatable {
    public let cachedFileCount: Int
    public let cacheBytes: Int64

    public init(cachedFileCount: Int, cacheBytes: Int64) {
        self.cachedFileCount = cachedFileCount
        self.cacheBytes = cacheBytes
    }
}

/// Measures and removes disposable files from the application cache directory only.
public enum StorageCleaner {
    public static func metrics(fileManager: FileManager = .default) throws -> StorageMetrics {
        guard let cache = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first,
              fileManager.fileExists(atPath: cache.path) else {
            return StorageMetrics(cachedFileCount: 0, cacheBytes: 0)
        }
        guard let enumerator = fileManager.enumerator(
            at: cache,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return StorageMetrics(cachedFileCount: 0, cacheBytes: 0)
        }
        var fileCount = 0
        var totalBytes: Int64 = 0
        while let item = enumerator.nextObject() as? URL {
            let values = try item.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values.isRegularFile == true else { continue }
            fileCount += 1
            totalBytes += Int64(values.fileSize ?? 0)
        }
        return StorageMetrics(cachedFileCount: fileCount, cacheBytes: totalBytes)
    }

    public static func clearCache(
        protecting activeFiles: Set<URL> = [],
        fileManager: FileManager = .default
    ) throws {
        guard let cache = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first else { return }
        try clearContents(at: cache, protecting: activeFiles, fileManager: fileManager)
    }

    /// Removes disposable children while preserving protected queue paths and symbolic links.
    public static func clearContents(
        at directory: URL,
        protecting activeFiles: Set<URL> = [],
        fileManager: FileManager = .default
    ) throws {
        let protectedPaths = activeFiles.map { $0.standardizedFileURL.resolvingSymlinksInPath().path }
        for item in try fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isSymbolicLinkKey]
        ) {
            let itemPath = item.standardizedFileURL.resolvingSymlinksInPath().path
            let protectsActiveFile = protectedPaths.contains { path in
                path == itemPath || path.hasPrefix(itemPath + "/")
            }
            let isSymlink = (try? item.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true
            guard !protectsActiveFile, !isSymlink else { continue }
            try fileManager.removeItem(at: item)
        }
    }
}
