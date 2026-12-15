// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation

/// Pure-Swift ZIP archive reader and writer used to unpack and repack `.ipa` bundles without external dependencies.
public enum ZipArchiveService {
    public struct Entry: Sendable, Equatable {
        public var path: String
        public var data: Data
        public var posixPermissions: UInt16
        public var isDirectory: Bool

        public init(path: String, data: Data, posixPermissions: UInt16 = 0o644, isDirectory: Bool = false) {
            self.path = path
            self.data = data
            self.posixPermissions = posixPermissions
            self.isDirectory = isDirectory
        }
    }

    /// Compact metadata for one central-directory entry; the entry payload is not read.
    public struct EntryMetadata: Sendable, Equatable {
        public let path: String
        public let uncompressedSize: Int64
        public let posixPermissions: UInt16
        public let isDirectory: Bool

        public init(path: String, uncompressedSize: Int64, posixPermissions: UInt16, isDirectory: Bool) {
            self.path = path
            self.uncompressedSize = uncompressedSize
            self.posixPermissions = posixPermissions
            self.isDirectory = isDirectory
        }
    }

    /// Extracts an archive using bounded, chunked I/O. The archive itself and inflated entries
    /// are never materialized as whole-file `Data` values.
    public static func extractArchive(
        at archiveURL: URL,
        to destinationDirectory: URL,
        maximumUncompressedBytes: Int64? = 8_589_934_592,
        fileManager: FileManager = .default,
        control: ExtractionControl? = nil,
        onEntryProgress: (@Sendable (Int, Int) -> Void)? = nil
    ) throws {
        try extractArchiveStreaming(
            at: archiveURL,
            to: destinationDirectory,
            maximumUncompressedBytes: maximumUncompressedBytes ?? Self.defaultMaximumUncompressedBytes,
            fileManager: fileManager,
            control: control,
            onEntryProgress: onEntryProgress
        )
    }

    /// Thread-safe cooperative controls checked between archive entries while streaming extraction.
    public final class ExtractionControl: @unchecked Sendable {
        private let condition = NSCondition()
        private var paused: Bool
        private var cancelled = false
        private var waiting = false

        public init(paused: Bool = false) { self.paused = paused }

        public var isPaused: Bool {
            condition.lock(); defer { condition.unlock() }
            return paused && !cancelled
        }

        public var isWaitingForResume: Bool {
            condition.lock(); defer { condition.unlock() }
            return waiting
        }

        public func pause() {
            condition.lock(); defer { condition.unlock() }
            if !cancelled { paused = true }
        }

        public func resume() {
            condition.lock(); defer { condition.unlock() }
            paused = false
            condition.broadcast()
        }

        public func cancel() {
            condition.lock(); defer { condition.unlock() }
            cancelled = true
            paused = false
            condition.broadcast()
        }

        func waitUntilResumed() throws {
            condition.lock()
            defer { condition.unlock() }
            while paused && !cancelled {
                waiting = true
                condition.wait()
            }
            waiting = false
            if cancelled { throw CancellationError() }
        }
    }

    /// Default expanded-size limit for file-backed archives. This deliberately permits multi-gigabyte
    /// application bundles while bounding malformed ZIP64 sizes and decompression bombs.
    public static let defaultMaximumUncompressedBytes: Int64 = 8_589_934_592

    /// Maximum central-directory size accepted by APIs that return entry metadata in memory.
    public static let maximumStreamingCentralDirectoryBytes = 64 * 1_024 * 1_024

    /// Maximum aggregate payload returned by the selected-entry streaming reader.
    /// Full archives are never materialized; callers should request only small metadata and binaries.
    public static let maximumStreamingEntryReadBytes: Int64 = 512 * 1_024 * 1_024

    public static func extractArchive(
        data: Data,
        to destinationDirectory: URL,
        maximumUncompressedBytes: Int64? = nil,
        fileManager: FileManager = .default
    ) throws {
        let entries = try readEntries(from: data, maximumUncompressedBytes: maximumUncompressedBytes)
        try fileManager.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
        let resolvedRoot = destinationDirectory.standardizedFileURL.path

        for entry in entries {
            guard let safeRelative = sanitizeRelativePath(entry.path), !safeRelative.isEmpty else {
                throw KagiError.invalidInput("Archive contains an unsafe path: \(entry.path)")
            }
            let targetURL = safeRelative.split(separator: "/").reduce(destinationDirectory.standardizedFileURL) {
                $0.appendingPathComponent(String($1))
            }.standardizedFileURL
            let rootPrefix = resolvedRoot.hasSuffix("/") ? resolvedRoot : resolvedRoot + "/"
            guard targetURL.path == resolvedRoot || targetURL.path.hasPrefix(rootPrefix) else {
                throw KagiError.invalidInput("Archive contains an unsafe path: \(entry.path)")
            }

            if entry.isDirectory {
                try fileManager.createDirectory(at: targetURL, withIntermediateDirectories: true)
            } else {
                try fileManager.createDirectory(
                    at: targetURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try entry.data.write(to: targetURL, options: .atomic)
                let perms = entry.posixPermissions != 0 ? Int(entry.posixPermissions & 0o777) : 0o644
                do {
                    try fileManager.setAttributes([.posixPermissions: perms], ofItemAtPath: targetURL.path)
                } catch {
                    let nsError = error as NSError
                    let posix = nsError.domain == NSPOSIXErrorDomain ? " (POSIX errno \(nsError.code))" : ""
                    throw KagiError.storage(
                        "Could not apply archive file permissions to \(targetURL.path)\(posix): "
                            + nsError.localizedDescription
                    )
                }
            }
        }
    }

    public static func createArchive(from sourceDirectory: URL,
                                     to destinationArchiveURL: URL,
                                     fileManager: FileManager = .default) throws {
        var entries: [Entry] = []
        let baseURL = sourceDirectory.standardizedFileURL
        guard let enumerator = fileManager.enumerator(
            at: baseURL,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: []
        ) else {
            throw KagiError.storage("Unable to enumerate staged archive directory.")
        }

        for case let fileURL as URL in enumerator {
            let standardized = fileURL.standardizedFileURL
            guard standardized.path.hasPrefix(baseURL.path + "/") else { continue }
            let relativePath = String(standardized.path.dropFirst(baseURL.path.count + 1))
            guard !relativePath.isEmpty else { continue }

            let values = try? standardized.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if values?.isSymbolicLink == true {
                continue
            }
            let attrs = try? fileManager.attributesOfItem(atPath: standardized.path)
            let posix = (attrs?[.posixPermissions] as? NSNumber)?.uint16Value
                ?? (values?.isDirectory == true ? 0o755 : 0o644)

            if values?.isDirectory == true {
                entries.append(Entry(path: relativePath + "/",
                                     data: Data(),
                                     posixPermissions: posix,
                                     isDirectory: true))
            } else {
                let fileData = try Data(contentsOf: standardized)
                entries.append(Entry(path: relativePath, data: fileData, posixPermissions: posix, isDirectory: false))
            }
        }

        let archiveData = try writeEntries(entries)
        try fileManager.createDirectory(
            at: destinationArchiveURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try archiveData.write(to: destinationArchiveURL, options: .atomic)
    }
}
