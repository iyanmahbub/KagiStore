// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Reconstructs Library archive URLs after iOS rotates the app-container UUID.
public enum LibraryArchiveURLResolver {
    public static func relativePath(
        for archiveURL: URL,
        documentsDirectory: URL? = FileManager.default.urls(
            for: .documentDirectory,
            in: .userDomainMask
        ).first
    ) -> String? {
        guard archiveURL.isFileURL, let documentsDirectory else { return nil }
        let root = documentsDirectory.standardizedFileURL
        let archive = archiveURL.standardizedFileURL
        let prefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        guard archive.path.hasPrefix(prefix) else { return nil }
        let relative = String(archive.path.dropFirst(prefix.count))
        guard !relative.isEmpty,
              relative.split(separator: "/").allSatisfy({ $0 != "." && $0 != ".." }) else { return nil }
        return relative
    }

    public static func resolve(
        relativePath: String?,
        documentsDirectory: URL? = FileManager.default.urls(
            for: .documentDirectory,
            in: .userDomainMask
        ).first,
        fileManager: FileManager = .default
    ) -> URL? {
        guard let relativePath, let documentsDirectory else { return nil }
        let components = relativePath.split(separator: "/").map(String.init)
        guard !components.isEmpty,
              components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return nil }
        let root = documentsDirectory.standardizedFileURL
        let candidateURL = components.reduce(root) { $0.appendingPathComponent($1) }.standardizedFileURL
        let rootPrefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        guard candidateURL.path.hasPrefix(rootPrefix),
              isRegularFile(candidateURL, fileManager: fileManager) else { return nil }
        return candidateURL
    }

    public static func resolve(_ storedURL: URL?, fileManager: FileManager = .default) -> URL? {
        let documentsDirectory = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first
        let applicationSupportDirectory = fileManager.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first
        return resolve(
            storedURL,
            documentsDirectory: documentsDirectory,
            applicationSupportDirectory: applicationSupportDirectory,
            fileManager: fileManager
        )
    }

    static func resolve(
        _ storedURL: URL?,
        documentsDirectory: URL?,
        applicationSupportDirectory: URL?,
        fileManager: FileManager
    ) -> URL? {
        guard let storedURL, storedURL.isFileURL else { return nil }
        let original = storedURL.standardizedFileURL
        if isRegularFile(original, fileManager: fileManager) { return original }

        let roots = [documentsDirectory, applicationSupportDirectory].compactMap { $0?.standardizedFileURL }
        let components = original.pathComponents.filter { $0 != "/" }
        let markers: [(String, URL?)] = [
            ("Documents", documentsDirectory),
            ("Application Support", applicationSupportDirectory)
        ]
        for (marker, root) in markers {
            guard let root,
                  let markerIndex = components.lastIndex(where: {
                      $0.caseInsensitiveCompare(marker) == .orderedSame
                  }) else { continue }
            let tail = Array(components.dropFirst(markerIndex + 1))
            if let candidate = candidate(tail, under: root, fileManager: fileManager) { return candidate }
        }

        let fileName = original.lastPathComponent
        guard !fileName.isEmpty else { return nil }
        for root in roots {
            if let candidate = candidate([fileName], under: root, fileManager: fileManager) { return candidate }
            if let candidate = find(fileName: fileName, under: root, fileManager: fileManager) { return candidate }
        }
        return nil
    }

    private static func candidate(
        _ components: [String],
        under root: URL,
        fileManager: FileManager
    ) -> URL? {
        guard !components.isEmpty,
              components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return nil }
        let rootURL = root.standardizedFileURL
        let url = components.reduce(rootURL) { $0.appendingPathComponent($1) }.standardizedFileURL
        let rootPath = rootURL.path.hasSuffix("/") ? rootURL.path : rootURL.path + "/"
        guard url.path.hasPrefix(rootPath) else { return nil }
        return isRegularFile(url, fileManager: fileManager) ? url : nil
    }

    private static func find(fileName: String, under root: URL, fileManager: FileManager) -> URL? {
        guard let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(
                forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey]
            ) else { continue }
            if values.isSymbolicLink == true {
                if values.isDirectory == true { enumerator.skipDescendants() }
                continue
            }
            guard values.isRegularFile == true, url.lastPathComponent == fileName else { continue }
            return url.standardizedFileURL
        }
        return nil
    }

    private static func isRegularFile(_ url: URL, fileManager: FileManager) -> Bool {
        guard let values = try? fileManager.attributesOfItem(atPath: url.path),
              (values[.type] as? FileAttributeType) == .typeRegular else { return false }
        let resourceValues = try? url.resourceValues(forKeys: [.isSymbolicLinkKey])
        return resourceValues?.isSymbolicLink != true
    }
}
