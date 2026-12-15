// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Disk usage for app-private roots, measured without following symbolic links.
public struct PrivateStorageBreakdown: Equatable, Sendable {
    public struct Item: Equatable, Sendable {
        public let title: String
        public let byteCount: Int64

        public init(title: String, byteCount: Int64) {
            self.title = title
            self.byteCount = max(0, byteCount)
        }
    }

    public let documents: Item
    public let libraryDatabasesAndCaches: Item
    public let temporaryStaging: Item
    public let retainedResignSources: Item

    public var totalBytes: Int64 {
        documents.byteCount + libraryDatabasesAndCaches.byteCount
            + temporaryStaging.byteCount + retainedResignSources.byteCount
    }

    public static func measure(
        documentsDirectory: URL,
        libraryDirectory: URL,
        temporaryDirectory: URL,
        retainedSourceBundles: [URL],
        fileManager: FileManager = .default
    ) -> Self {
        let uniqueSources = Set(retainedSourceBundles.map(\.standardizedFileURL))
        let retained = uniqueSources.reduce(Int64.zero) { $0 + size(of: $1, fileManager: fileManager) }
        let documentsRoot = documentsDirectory.standardizedFileURL.path + "/"
        let retainedWithinDocuments = uniqueSources.filter { $0.path.hasPrefix(documentsRoot) }
            .reduce(Int64.zero) { $0 + size(of: $1, fileManager: fileManager) }
        let documentsBytes = max(0, size(of: documentsDirectory, fileManager: fileManager) - retainedWithinDocuments)
        return Self(
            documents: Item(title: "Documents", byteCount: documentsBytes),
            libraryDatabasesAndCaches: Item(
                title: "Library databases & caches",
                byteCount: size(of: libraryDirectory, fileManager: fileManager)
            ),
            temporaryStaging: Item(title: "Temporary staging", byteCount: size(of: temporaryDirectory, fileManager: fileManager)),
            retainedResignSources: Item(title: "Retained re-sign source bundles", byteCount: retained)
        )
    }

    private static func size(of root: URL, fileManager: FileManager) -> Int64 {
        guard let attributes = try? fileManager.attributesOfItem(atPath: root.path),
              let type = attributes[.type] as? FileAttributeType else { return 0 }
        if type == .typeRegular {
            return (attributes[.size] as? NSNumber)?.int64Value ?? 0
        }
        guard type == .typeDirectory,
              let enumerator = fileManager.enumerator(
                at: root,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey],
                options: []
              ) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey]),
                  values.isRegularFile == true,
                  values.isSymbolicLink != true else { continue }
            total += Int64(values.fileSize ?? 0)
        }
        return total
    }
}
