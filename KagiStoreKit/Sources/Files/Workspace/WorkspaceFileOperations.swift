//
//  WorkspaceFileOperations.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Safe, app-owned workspace folder operations shared by the Files UI and tests.
public enum WorkspaceFileOperations {
    public enum OperationError: LocalizedError, Equatable {
        case invalidName
        case outsideWorkspace
        case symbolicLink
        case destinationExists

        public var errorDescription: String? {
            switch self {
            case .invalidName:
                "Choose a non-empty name without path separators."
            case .outsideWorkspace:
                "This operation is limited to KagiStore's workspace."
            case .symbolicLink:
                "Symbolic links cannot be created or renamed in the workspace."
            case .destinationExists:
                "An item with that name already exists in this folder."
            }
        }
    }

    /// Creates one child folder without overwriting or implicitly creating parent directories.
    @discardableResult
    public static func createFolder(
        named rawName: String,
        in parent: URL,
        root: URL,
        fileManager: FileManager = .default
    ) throws -> URL {
        let name = try safeName(rawName)
        let resolvedRoot = resolved(root)
        let resolvedParent = resolved(parent)
        guard isContained(resolvedParent, by: resolvedRoot),
            isRealDirectory(resolvedParent)
        else { throw OperationError.outsideWorkspace }

        let destination = resolvedParent.appendingPathComponent(name, isDirectory: true)
        guard !fileManager.fileExists(atPath: destination.path) else {
            throw OperationError.destinationExists
        }
        try fileManager.createDirectory(at: destination, withIntermediateDirectories: false)
        return destination
    }

    /// Renames a regular workspace item, preserving its parent and refusing links or collisions.
    @discardableResult
    public static func rename(
        itemAt item: URL,
        to rawName: String,
        root: URL,
        fileManager: FileManager = .default
    ) throws -> URL {
        let name = try safeName(rawName)
        let values = try item.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
        guard values.isSymbolicLink != true else { throw OperationError.symbolicLink }
        let resolvedRoot = resolved(root)
        let resolvedItem = resolved(item)
        guard isContained(resolvedItem, by: resolvedRoot), resolvedItem != resolvedRoot else {
            throw OperationError.outsideWorkspace
        }
        let parent = resolvedItem.deletingLastPathComponent()
        guard isContained(parent, by: resolvedRoot), isRealDirectory(parent) else {
            throw OperationError.outsideWorkspace
        }

        let destination = parent.appendingPathComponent(name, isDirectory: values.isDirectory == true)
        if destination == resolvedItem { return destination }
        guard !fileManager.fileExists(atPath: destination.path) else {
            throw OperationError.destinationExists
        }
        try fileManager.moveItem(at: resolvedItem, to: destination)
        return destination
    }

    private static func safeName(_ rawName: String) throws -> String {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != ".", name != "..",
            !name.contains("/"), !name.contains("\\"), !name.contains("\0")
        else { throw OperationError.invalidName }
        return name
    }

    private static func resolved(_ url: URL) -> URL {
        url.standardizedFileURL.resolvingSymlinksInPath()
    }

    private static func isContained(_ candidate: URL, by root: URL) -> Bool {
        let candidatePath = candidate.standardizedFileURL.path
        let rootPath = root.standardizedFileURL.path
        return candidatePath == rootPath || candidatePath.hasPrefix(rootPath + "/")
    }

    private static func isRealDirectory(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        else { return false }
        return values.isDirectory == true && values.isSymbolicLink != true
    }
}
