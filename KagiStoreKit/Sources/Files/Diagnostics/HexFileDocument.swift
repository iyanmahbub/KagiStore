//
//  HexFileDocument.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Bounded, sandbox-aware byte inspection for a regular file in an
/// app-owned directory. Reads are windowed; edits are intentionally limited
/// to a single byte and small files, with an atomic replacement on save.
public enum HexFileDocument {
    public static let pageSize = 4_096
    public static let maximumEditableSize: Int64 = 16 * 1_024 * 1_024

    static func validateEditableSize(_ size: Int64) throws {
        guard size <= maximumEditableSize else {
            throw DocumentError.tooLargeToEdit
        }
    }

    public struct Page: Sendable, Equatable {
        public let fileSize: Int64
        public let offset: Int64
        public let bytes: Data
        public let modifiedAt: Date?

        public init(
            fileSize: Int64, offset: Int64, bytes: Data,
            modifiedAt: Date?
        ) {
            self.fileSize = fileSize
            self.offset = offset
            self.bytes = bytes
            self.modifiedAt = modifiedAt
        }
    }

    public enum DocumentError: Error, Equatable {
        case outsideWorkspace
        case notRegularFile
        case tooLargeToEdit
        case invalidOffset
        case fileChanged
        case ioFailure(String)
    }

    /// Reads a bounded window without loading the rest of a potentially large file.
    public static func readPage(
        at url: URL, workspace: URL,
        offset: Int64 = 0,
        length: Int = pageSize
    ) throws -> Page {
        try validateLocation(url, workspace: workspace)
        guard length > 0, length <= pageSize, offset >= 0 else {
            throw DocumentError.invalidOffset
        }
        let attributes = try fileAttributes(at: url)
        let size = attributes.size
        guard offset <= size else { throw DocumentError.invalidOffset }

        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            try handle.seek(toOffset: UInt64(offset))
            let count = Int(min(Int64(length), size - offset))
            let data = try handle.read(upToCount: count) ?? Data()
            return Page(
                fileSize: size, offset: offset, bytes: data,
                modifiedAt: attributes.modifiedAt)
        } catch let error as DocumentError {
            throw error
        } catch {
            throw DocumentError.ioFailure(error.localizedDescription)
        }
    }

    /// Replaces one byte without changing the file length. The expected page
    /// metadata prevents a stale inspector from silently overwriting a newer edit.
    public static func replaceByte(
        at url: URL, workspace: URL,
        fileOffset: Int64, with value: UInt8,
        expectedPage: Page
    ) throws {
        try validateLocation(url, workspace: workspace)
        let before = try fileAttributes(at: url)
        try validateEditableSize(before.size)
        guard before.size == expectedPage.fileSize,
            before.modifiedAt == expectedPage.modifiedAt
        else {
            throw DocumentError.fileChanged
        }
        guard fileOffset >= 0, fileOffset < before.size else {
            throw DocumentError.invalidOffset
        }

        do {
            var contents = try Data(contentsOf: url, options: [.mappedIfSafe])
            guard Int64(contents.count) == before.size else {
                throw DocumentError.fileChanged
            }
            contents[Int(fileOffset)] = value

            // Re-check immediately before the atomic replacement. Never follow
            // a link that appeared after the inspector opened the document.
            try validateLocation(url, workspace: workspace)
            let current = try fileAttributes(at: url)
            guard current.size == before.size,
                current.modifiedAt == before.modifiedAt
            else {
                throw DocumentError.fileChanged
            }
            try contents.write(to: url, options: [.atomic, .completeFileProtection])
        } catch let error as DocumentError {
            throw error
        } catch {
            throw DocumentError.ioFailure(error.localizedDescription)
        }
    }

    private struct Attributes {
        let size: Int64
        let modifiedAt: Date?
    }

    private static func fileAttributes(at url: URL) throws -> Attributes {
        do {
            let values = try url.resourceValues(forKeys: [
                .isRegularFileKey,
                .isSymbolicLinkKey,
                .fileSizeKey,
                .contentModificationDateKey,
            ])
            guard values.isRegularFile == true, values.isSymbolicLink != true,
                let size = values.fileSize, size >= 0
            else {
                throw DocumentError.notRegularFile
            }
            return Attributes(
                size: Int64(size),
                modifiedAt: values.contentModificationDate)
        } catch let error as DocumentError {
            throw error
        } catch {
            throw DocumentError.ioFailure(error.localizedDescription)
        }
    }

    private static func validateLocation(_ url: URL, workspace: URL) throws {
        guard url.isFileURL, workspace.isFileURL else {
            throw DocumentError.outsideWorkspace
        }
        let rootPath = workspace.standardizedFileURL.resolvingSymlinksInPath().path
        let resolvedPath = url.standardizedFileURL.resolvingSymlinksInPath().path
        guard resolvedPath != rootPath,
            resolvedPath.hasPrefix(rootPath + "/")
        else {
            throw DocumentError.outsideWorkspace
        }
        let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey])
        guard values?.isSymbolicLink != true else {
            throw DocumentError.notRegularFile
        }
    }
}
