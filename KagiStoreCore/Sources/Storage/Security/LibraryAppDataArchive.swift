// Copyright (c) KagiStore. All rights reserved.

import CryptoKit
import Foundation

/// A versioned, integrity-checked snapshot of one app's local container data and Library metadata.
public struct LibraryAppDataArchive: Codable, Sendable, Equatable {
    public struct Payload: Codable, Sendable, Equatable {
        public let version: Int
        public let bundleIdentifier: String
        public let metadata: [String: String]
        public let files: [String: Data]

        public init(bundleIdentifier: String, metadata: [String: String], files: [String: Data]) {
            version = 1
            self.bundleIdentifier = bundleIdentifier
            self.metadata = metadata
            self.files = files
        }
    }

    public let payload: Payload
    public let sha256: String

    public init(payload: Payload) throws {
        self.payload = payload
        sha256 = Self.digest(try Self.canonicalData(payload))
    }

    public static func snapshot(
        directory: URL,
        bundleIdentifier: String,
        metadata: [String: String],
        fileManager: FileManager = .default
    ) throws -> Self {
        var files: [String: Data] = [:]
        if fileManager.fileExists(atPath: directory.path) {
            let root = directory.standardizedFileURL
            let prefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
            guard let enumerator = fileManager.enumerator(
                at: root,
                includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                options: []
            ) else { throw ArchiveError.invalidPath }
            for case let fileURL as URL in enumerator {
                let values = try fileURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard values.isSymbolicLink != true,
                      values.isRegularFile == true,
                      fileURL.standardizedFileURL.path.hasPrefix(prefix) else { continue }
                let path = String(fileURL.standardizedFileURL.path.dropFirst(prefix.count))
                guard Self.isSafeRelativePath(path) else { throw ArchiveError.invalidPath }
                files[path] = try Data(contentsOf: fileURL)
            }
        }
        return try Self(payload: Payload(bundleIdentifier: bundleIdentifier, metadata: metadata, files: files))
    }

    public func encoded() throws -> Data {
        try JSONEncoder().encode(self)
    }

    public static func decodeAndVerify(_ data: Data) throws -> LibraryAppDataArchive {
        let archive = try JSONDecoder().decode(Self.self, from: data)
        guard archive.payload.version == 1,
              archive.sha256 == digest(try canonicalData(archive.payload)),
              !archive.payload.bundleIdentifier.isEmpty,
              archive.payload.files.keys.allSatisfy(isSafeRelativePath) else {
            throw ArchiveError.integrityCheckFailed
        }
        return archive
    }

    /// Writes to a sibling staging directory, then swaps it into place with rollback on failure.
    public func restoreAtomically(to destination: URL, fileManager: FileManager = .default) throws {
        guard payload.files.keys.allSatisfy(Self.isSafeRelativePath) else {
            throw ArchiveError.invalidPath
        }
        let parent = destination.deletingLastPathComponent()
        try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
        let staged = parent.appendingPathComponent(".restore-\(UUID().uuidString)", isDirectory: true)
        let previous = parent.appendingPathComponent(".previous-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: staged, withIntermediateDirectories: false)
        do {
            for (relativePath, contents) in payload.files {
                let fileURL = relativePath.split(separator: "/").reduce(staged) {
                    $0.appendingPathComponent(String($1))
                }
                try fileManager.createDirectory(
                    at: fileURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try contents.write(to: fileURL, options: .atomic)
            }
            if fileManager.fileExists(atPath: destination.path) {
                try fileManager.moveItem(at: destination, to: previous)
            }
            do {
                try fileManager.moveItem(at: staged, to: destination)
                try? fileManager.removeItem(at: previous)
            } catch {
                if fileManager.fileExists(atPath: previous.path) {
                    try? fileManager.moveItem(at: previous, to: destination)
                }
                throw error
            }
        } catch {
            try? fileManager.removeItem(at: staged)
            throw error
        }
    }

    public enum ArchiveError: LocalizedError, Equatable {
        case integrityCheckFailed
        case invalidPath

        public var errorDescription: String? {
            switch self {
            case .integrityCheckFailed: "The app data archive failed its version or SHA-256 integrity check."
            case .invalidPath: "The app data archive contains an unsafe or unreadable file path."
            }
        }
    }

    private static func canonicalData(_ payload: Payload) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(payload)
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func isSafeRelativePath(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\\") else { return false }
        return path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy {
            !$0.isEmpty && $0 != "." && $0 != ".."
        }
    }
}
