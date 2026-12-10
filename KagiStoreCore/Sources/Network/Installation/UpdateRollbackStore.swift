// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Metadata and local archive snapshots for restoring an installed app after an update.
public actor UpdateRollbackStore {
    public struct BackupRecord: Codable, Equatable, Identifiable, Sendable {
        public let id: UUID
        public let appID: UUID
        public let appName: String
        public let version: String
        public let originalArchiveURL: URL
        public let backupArchiveURL: URL
        public let createdAt: Date

        public init(
            id: UUID = UUID(),
            appID: UUID,
            appName: String,
            version: String,
            originalArchiveURL: URL,
            backupArchiveURL: URL,
            createdAt: Date = .now
        ) {
            self.id = id
            self.appID = appID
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
            case .missingArchive: "No local app archive is available to back up."
            case .unreadableArchive: "The app archive could not be copied for rollback."
            }
        }
    }

    private let directoryURL: URL
    private let indexURL: URL

    public init(directoryURL: URL? = nil) {
        let base = directoryURL ?? FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first?.appendingPathComponent("KagiStore/UpdateBackups", isDirectory: true)
            ?? FileManager.default.temporaryDirectory.appendingPathComponent(
                "KagiStore/UpdateBackups", isDirectory: true
            )
        self.directoryURL = base
        self.indexURL = base.appendingPathComponent("index.json")
    }

    /// Copies the current IPA before an update is queued and persists rollback metadata.
    @discardableResult
    public func createBackup(
        appID: UUID,
        appName: String,
        version: String,
        archiveURL: URL?
    ) throws -> BackupRecord {
        guard let archiveURL, archiveURL.isFileURL else { throw StoreError.missingArchive }
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: archiveURL.path) else {
            throw StoreError.missingArchive
        }
        try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        let destination = directoryURL.appendingPathComponent(
            "\(appID.uuidString)-\(UUID().uuidString).ipa"
        )
        do {
            try fileManager.copyItem(at: archiveURL, to: destination)
        } catch {
            throw StoreError.unreadableArchive
        }
        let record = BackupRecord(
            appID: appID,
            appName: appName,
            version: version,
            originalArchiveURL: archiveURL,
            backupArchiveURL: destination
        )
        var records = loadRecords()
        records.insert(record, at: 0)
        try JSONEncoder().encode(records).write(to: indexURL, options: .atomic)
        return record
    }

    public func records() -> [BackupRecord] {
        loadRecords().filter { FileManager.default.fileExists(atPath: $0.backupArchiveURL.path) }
    }

    public func deleteBackup(id: UUID) throws {
        let records = loadRecords()
        guard let record = records.first(where: { $0.id == id }) else { return }
        try? FileManager.default.removeItem(at: record.backupArchiveURL)
        let updated = records.filter { $0.id != id }
        try JSONEncoder().encode(updated).write(to: indexURL, options: .atomic)
    }

    private func loadRecords() -> [BackupRecord] {
        guard let data = try? Data(contentsOf: indexURL),
              let records = try? JSONDecoder().decode([BackupRecord].self, from: data) else {
            return []
        }
        return records
    }
}
