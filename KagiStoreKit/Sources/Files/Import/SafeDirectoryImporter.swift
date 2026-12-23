//
//  SafeDirectoryImporter.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Copies a user-selected directory into app-owned storage as one transaction.
/// Symbolic links and special filesystem objects are rejected; existing
/// destination entries are never overwritten.
public enum SafeDirectoryImporter {
    public enum ImportError: LocalizedError, Equatable {
        case notLocalDirectory
        case invalidDirectory
        case symbolicLinkOrSpecialFile
        case exceedsMaximumSize
        case coordinationFailed(String)
        case copyFailed(String)

        public var errorDescription: String? {
            switch self {
            case .notLocalDirectory:
                "Choose a local folder from Files or download it before importing."
            case .invalidDirectory:
                "The selected folder could not be read as a regular directory."
            case .symbolicLinkOrSpecialFile:
                "The selected folder contains a symbolic link or unsupported filesystem item."
            case .exceedsMaximumSize:
                "The selected folder exceeds KagiStore's import size limit."
            case .coordinationFailed(let detail):
                "The file provider could not prepare this folder: \(detail)"
            case .copyFailed(let detail):
                "KagiStore could not import this folder: \(detail)"
            }
        }
    }

    /// Copies `source` under `destinationDirectory`, choosing a non-colliding
    /// name and removing all partial output if validation or copying fails.
    @discardableResult
    public static func copy(
        from source: URL,
        to destinationDirectory: URL,
        maximumSize: Int64,
        fileManager: FileManager = .default
    ) throws -> URL {
        guard source.isFileURL else { throw ImportError.notLocalDirectory }
        let hasScope = source.startAccessingSecurityScopedResource()
        defer { if hasScope { source.stopAccessingSecurityScopedResource() } }

        let sourceValues = try source.resourceValues(
            forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard sourceValues.isDirectory == true,
            sourceValues.isSymbolicLink != true
        else { throw ImportError.invalidDirectory }

        let destinationValues = try? destinationDirectory.resourceValues(
            forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard destinationValues?.isDirectory == true,
            destinationValues?.isSymbolicLink != true
        else { throw ImportError.invalidDirectory }

        let temporary =
            destinationDirectory
            .appendingPathComponent(".\(UUID().uuidString).folder-import", isDirectory: true)
        do {
            try coordinatedCopy(
                from: source,
                to: temporary,
                maximumSize: maximumSize,
                fileManager: fileManager)
            let name = safeFolderName(source.lastPathComponent)
            let finalURL = try uniqueDestination(
                named: name, in: destinationDirectory, fileManager: fileManager)
            try fileManager.moveItem(at: temporary, to: finalURL)
            return finalURL
        } catch {
            try? fileManager.removeItem(at: temporary)
            if let error = error as? ImportError { throw error }
            throw ImportError.copyFailed(error.localizedDescription)
        }
    }

    private static func coordinatedCopy(
        from source: URL,
        to temporary: URL,
        maximumSize: Int64,
        fileManager: FileManager
    ) throws {
        var coordinationError: NSError?
        var copyError: (any Error)?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(readingItemAt: source, options: [], error: &coordinationError) {
            readableURL in
            do {
                try copyTree(
                    from: readableURL,
                    to: temporary,
                    maximumSize: maximumSize,
                    fileManager: fileManager)
                _ = try directorySize(
                    temporary,
                    maximumSize: maximumSize,
                    fileManager: fileManager)
            } catch {
                copyError = error
            }
        }
        if let coordinationError {
            throw ImportError.coordinationFailed(coordinationError.localizedDescription)
        }
        if let copyError { throw copyError }
    }

    private static func copyTree(
        from source: URL,
        to destination: URL,
        maximumSize: Int64,
        fileManager: FileManager
    ) throws {
        let values = try source.resourceValues(
            forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else {
            throw ImportError.invalidDirectory
        }
        try fileManager.createDirectory(at: destination, withIntermediateDirectories: false)
        var copiedBytes: Int64 = 0
        try copyChildren(
            from: source,
            to: destination,
            copiedBytes: &copiedBytes,
            maximumSize: maximumSize,
            fileManager: fileManager)
    }

    private static func copyChildren(
        from source: URL,
        to destination: URL,
        copiedBytes: inout Int64,
        maximumSize: Int64,
        fileManager: FileManager
    ) throws {
        let children = try fileManager.contentsOfDirectory(
            at: source, includingPropertiesForKeys: nil, options: []
        )
        .sorted { $0.lastPathComponent < $1.lastPathComponent }
        for child in children {
            let values = try child.resourceValues(
                forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard values.isSymbolicLink != true else {
                throw ImportError.symbolicLinkOrSpecialFile
            }
            let target = destination.appendingPathComponent(child.lastPathComponent)
            if values.isDirectory == true {
                try fileManager.createDirectory(
                    at: target, withIntermediateDirectories: false)
                try copyChildren(
                    from: child,
                    to: target,
                    copiedBytes: &copiedBytes,
                    maximumSize: maximumSize,
                    fileManager: fileManager)
            } else if values.isRegularFile == true {
                let fileSize = Int64(values.fileSize ?? 0)
                let (total, overflow) = copiedBytes.addingReportingOverflow(fileSize)
                guard !overflow, total <= maximumSize else {
                    throw ImportError.exceedsMaximumSize
                }
                copiedBytes = total
                try fileManager.copyItem(at: child, to: target)
            } else {
                throw ImportError.symbolicLinkOrSpecialFile
            }
        }
    }

    private static func directorySize(
        _ directory: URL,
        maximumSize: Int64,
        fileManager: FileManager
    ) throws -> Int64 {
        let enumerator = fileManager.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey],
            options: [])
        guard let enumerator else { throw ImportError.invalidDirectory }
        var total: Int64 = 0
        while let item = enumerator.nextObject() as? URL {
            let values = try item.resourceValues(
                forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard values.isSymbolicLink != true else {
                throw ImportError.symbolicLinkOrSpecialFile
            }
            if values.isRegularFile == true {
                let (next, overflow) = total.addingReportingOverflow(
                    Int64(values.fileSize ?? 0))
                guard !overflow, next <= maximumSize else {
                    throw ImportError.exceedsMaximumSize
                }
                total = next
            } else if values.isDirectory != true {
                throw ImportError.symbolicLinkOrSpecialFile
            }
        }
        return total
    }

    private static func safeFolderName(_ name: String) -> String {
        let candidate = URL(fileURLWithPath: name).lastPathComponent
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return candidate.isEmpty || candidate == "." || candidate == ".."
            ? "Imported Folder"
            : candidate
    }

    private static func uniqueDestination(
        named name: String,
        in directory: URL,
        fileManager: FileManager
    ) throws -> URL {
        var candidate = directory.appendingPathComponent(name, isDirectory: true)
        var suffix = 2
        while fileManager.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent("\(name) (\(suffix))", isDirectory: true)
            suffix += 1
            guard suffix < 10_000 else { throw ImportError.copyFailed("too many name collisions") }
        }
        return candidate
    }
}
