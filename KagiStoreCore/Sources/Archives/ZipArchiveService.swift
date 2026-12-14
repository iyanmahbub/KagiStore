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

    /// Extracts an archive using bounded, chunked I/O. The archive itself and inflated entries
    /// are never materialized as whole-file `Data` values.
    public static func extractArchive(
        at archiveURL: URL,
        to destinationDirectory: URL,
        maximumUncompressedBytes: Int64? = 8_589_934_592,
        fileManager: FileManager = .default
    ) throws {
        try extractArchiveStreaming(
            at: archiveURL,
            to: destinationDirectory,
            maximumUncompressedBytes: maximumUncompressedBytes ?? Self.defaultMaximumUncompressedBytes,
            fileManager: fileManager
        )
    }

    /// Default expanded-size limit for file-backed archives. This deliberately permits multi-gigabyte
    /// application bundles while bounding malformed ZIP64 sizes and decompression bombs.
    public static let defaultMaximumUncompressedBytes: Int64 = 8_589_934_592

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
