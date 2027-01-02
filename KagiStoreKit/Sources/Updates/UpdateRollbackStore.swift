//
//  UpdateRollbackStore.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Keeps the package that was installed before an update, so an update that
/// misbehaves can be undone without finding the old build again.
///
/// The copy is a plain `.ipa` beside an index; nothing here signs, installs or
/// modifies a package. Retention is bounded — one previous build per app and a
/// total count cap — because keeping every build of every app is how a library
/// silently fills the phone.
public actor UpdateRollbackStore {
    /// One kept build.
    public struct BackupRecord: Codable, Equatable, Identifiable, Sendable {
        public let id: UUID
        public let bundleIdentifier: String
        public let appName: String
        public let version: String
        public let originalArchiveURL: URL?
        public let backupArchiveURL: URL
        public let createdAt: Date

        public init(
            id: UUID = UUID(),
            bundleIdentifier: String,
            appName: String,
            version: String,
            originalArchiveURL: URL?,
            backupArchiveURL: URL,
            createdAt: Date = Date()
        ) {
            self.id = id
            self.bundleIdentifier = bundleIdentifier
            self.appName = appName
            self.version = version
            self.originalArchiveURL = originalArchiveURL
            self.backupArchiveURL = backupArchiveURL
            self.createdAt = createdAt
        }
    }

    public enum StoreError: LocalizedError, Equatable {
        case missingArchive
        case unreadableArchive

        public var errorDescription: String? {
            switch self {
            case .missingArchive: "There is no local package to keep as a rollback copy."
            case .unreadableArchive: "The package could not be copied for rollback."
            }
        }
    }

    /// One kept build per app: a second update of the same app replaces the first.
    public static let backupsPerApp = 1
    /// The most builds kept across every app.
    public static let maximumBackups = 12
    /// One kept build may not exceed this, so a huge package cannot fill the disk.
    public static let maximumBackupBytes: Int64 = 2 * 1_024 * 1_024 * 1_024

    private let directoryURL: URL
    private let indexURL: URL

    public init(directoryURL: URL? = nil) {
        let base =
            directoryURL
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?
            .appendingPathComponent("KagiStore/UpdateBackups", isDirectory: true)
            ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("KagiStore/UpdateBackups", isDirectory: true)
        self.directoryURL = base
        self.indexURL = base.appendingPathComponent("index.json")
    }

    /// Copies `archiveURL` and records it as the build an update replaces.
    @discardableResult
    public func createBackup(
        bundleIdentifier: String,
        appName: String,
        version: String,
        archiveURL: URL?
    ) throws -> BackupRecord {
        guard let archiveURL, archiveURL.isFileURL else { throw StoreError.missingArchive }
        let manager = FileManager.default
        guard archiveURL.pathExtension.lowercased() == "ipa" || archiveURL.pathExtension.lowercased() == "tipa",
            let sourceValues = try? archiveURL.resourceValues(
                forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
            sourceValues.isRegularFile == true,
            sourceValues.isSymbolicLink != true,
            let sourceSize = sourceValues.fileSize,
            sourceSize > 0,
            Int64(sourceSize) <= Self.maximumBackupBytes
        else { throw StoreError.unreadableArchive }

        try manager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        let destination = directoryURL.appendingPathComponent(
            "\(Self.fileStem(for: bundleIdentifier))-\(UUID().uuidString).ipa")
        do {
            try manager.copyItem(at: archiveURL, to: destination)
            let copiedValues = try destination.resourceValues(
                forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard copiedValues.isRegularFile == true,
                copiedValues.isSymbolicLink != true,
                copiedValues.fileSize == sourceSize
            else {
                try? manager.removeItem(at: destination)
                throw StoreError.unreadableArchive
            }
        } catch {
            try? manager.removeItem(at: destination)
            throw StoreError.unreadableArchive
        }
        let record = BackupRecord(
            bundleIdentifier: bundleIdentifier,
            appName: appName,
            version: version,
            originalArchiveURL: archiveURL,
            backupArchiveURL: destination)

        var records = loadRecords()
        // Replacing an existing copy for this app first, then refusing to grow
        // past the global cap, keeps one update from evicting every other app.
        let superseded = records.filter { $0.bundleIdentifier == bundleIdentifier }
        records.removeAll { $0.bundleIdentifier == bundleIdentifier }
        records.insert(record, at: 0)
        if records.count > Self.maximumBackups {
            records = Array(records.prefix(Self.maximumBackups))
        }
        do {
            try persist(records)
        } catch {
            try? manager.removeItem(at: destination)
            throw error
        }
        for old in superseded { try? manager.removeItem(at: old.backupArchiveURL) }
        return record
    }

    /// Kept builds whose files still exist, newest first.
    public func records() -> [BackupRecord] {
        loadRecords().filter { FileManager.default.fileExists(atPath: $0.backupArchiveURL.path) }
    }

    /// The build that would be restored for one app, when one is kept.
    public func backup(for bundleIdentifier: String) -> BackupRecord? {
        records().first { $0.bundleIdentifier == bundleIdentifier }
    }

    public func deleteBackup(id: UUID) throws {
        let records = loadRecords()
        guard let record = records.first(where: { $0.id == id }) else { return }
        try? FileManager.default.removeItem(at: record.backupArchiveURL)
        try persist(records.filter { $0.id != id })
    }

    /// Removes the copies of every app no longer in the library.
    public func prune(keeping bundleIdentifiers: Set<String>) throws {
        let records = loadRecords()
        let removed = records.filter { !bundleIdentifiers.contains($0.bundleIdentifier) }
        guard !removed.isEmpty else { return }
        try persist(records.filter { bundleIdentifiers.contains($0.bundleIdentifier) })
        for record in removed { try? FileManager.default.removeItem(at: record.backupArchiveURL) }
    }

    private func loadRecords() -> [BackupRecord] {
        guard let values = try? indexURL.resourceValues(
            forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
            values.isRegularFile == true,
            values.isSymbolicLink != true,
            let size = values.fileSize, size >= 0, size <= 256 * 1_024,
            let data = try? Data(contentsOf: indexURL),
            data.count <= 256 * 1_024,
            let records = try? JSONDecoder().decode([BackupRecord].self, from: data),
            records.count <= Self.maximumBackups,
            Set(records.map(\.id)).count == records.count,
            records.allSatisfy({ isSafeArchiveURL($0.backupArchiveURL) })
        else { return [] }
        return records
    }

    private func persist(_ records: [BackupRecord]) throws {
        guard records.count <= Self.maximumBackups,
            Set(records.map(\.id)).count == records.count,
            records.allSatisfy({ isSafeArchiveURL($0.backupArchiveURL) })
        else { throw StoreError.unreadableArchive }
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        let values = try directoryURL.resourceValues(
            forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else {
            throw StoreError.unreadableArchive
        }
        let data = try JSONEncoder().encode(records)
        guard data.count <= 256 * 1_024 else { throw StoreError.unreadableArchive }
        try data.write(to: indexURL, options: .atomic)
    }

    private func isSafeArchiveURL(_ url: URL) -> Bool {
        guard url.isFileURL,
            url.pathExtension.lowercased() == "ipa",
            url.standardizedFileURL.deletingLastPathComponent()
                == directoryURL.standardizedFileURL
        else { return false }
        guard FileManager.default.fileExists(atPath: url.path) else { return true }
        guard let values = try? url.resourceValues(
            forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
            values.isRegularFile == true, values.isSymbolicLink != true,
            let size = values.fileSize, size > 0,
            Int64(size) <= Self.maximumBackupBytes
        else { return false }
        return true
    }

    private static func fileStem(for bundleIdentifier: String) -> String {
        let safe = bundleIdentifier.map { character -> Character in
            character.isLetter || character.isNumber ? character : "-"
        }
        let stem = String(String(safe).prefix(96))
        return stem.isEmpty ? "app" : stem
    }
}
