// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Durable Library archive storage shared by direct-download and file-import paths.
public enum LibraryArchiveInbox {
    public enum InboxError: LocalizedError, Equatable {
        case unsupportedArchive

        public var errorDescription: String? { "Only IPA and TIPA archives can be added to the Library." }
    }

    public static let supportedExtensions: Set<String> = ["ipa", "tipa"]

    /// Promotes a completed download from temporary transport storage to a stable Library path.
    /// The destination is keyed by download ID, so observing the same completed transfer is idempotent.
    public static func persistCompletedDownload(
        from source: URL,
        downloadID: UUID,
        into directory: URL,
        fileManager: FileManager = .default
    ) throws -> URL {
        guard source.isFileURL else { throw SecurityScopedFileCopier.CopyError.notLocalFile }
        guard supportedExtensions.contains(source.pathExtension.lowercased()) else {
            throw InboxError.unsupportedArchive
        }
        let fileName = URL(fileURLWithPath: source.lastPathComponent).lastPathComponent
        let destination = directory.appendingPathComponent("download-\(downloadID.uuidString)-\(fileName)")
        if fileManager.fileExists(atPath: destination.path) {
            let values = try destination.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else {
                throw SecurityScopedFileCopier.CopyError.notRegularFile
            }
            return destination
        }

        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let staged = try SecurityScopedFileCopier.copy(
            from: source,
            to: directory,
            preferredName: fileName,
            fileManager: fileManager
        )
        do {
            try fileManager.moveItem(at: staged, to: destination)
            return destination
        } catch {
            try? fileManager.removeItem(at: staged)
            if fileManager.fileExists(atPath: destination.path) { return destination }
            throw error
        }
    }
}
