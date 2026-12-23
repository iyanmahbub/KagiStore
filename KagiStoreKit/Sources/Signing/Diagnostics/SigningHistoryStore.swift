//
//  SigningHistoryStore.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Bounded, atomic persistence for secret-free signing metadata.
public actor SigningHistoryStore {
    public enum HistoryError: Error, Equatable {
        case unsafeFile
        case oversizedFile
        case unsupportedVersion
        case corruptDocument
        case invalidRecord
    }

    private struct Envelope: Codable {
        let schemaVersion: Int
        let records: [SigningHistoryRecord]
    }

    private static let schemaVersion = 1
    private static let maximumFileBytes = 4 * 1_048_576
    private static let maximumRecords = 500

    public let fileURL: URL
    private var records: [SigningHistoryRecord] = []
    private var loaded = false
    private var blocksWritesUntilCleared = false
    private var recoveryNotice: String?

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    /// Loads the current envelope or migrates an earlier unversioned record array.
    /// Invalid rows are skipped without discarding valid neighbors. An invalid
    /// whole document is not overwritten until the caller explicitly clears it.
    @discardableResult
    public func load() throws -> [SigningHistoryRecord] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            records = []
            loaded = true
            return records
        }
        do {
            try validateFile()
        } catch let error as HistoryError {
            recoveryNotice = "Signing history is unsafe or outside the configured size limit and was not loaded. Clear it explicitly after reviewing the file location."
            blocksWritesUntilCleared = true
            loaded = true
            throw error
        }
        let data = try Data(contentsOf: fileURL, options: [.mappedIfSafe])
        guard data.count <= Self.maximumFileBytes else {
            recoveryNotice = "Signing history exceeded its safe size limit and was not loaded. Clear it to start a new history."
            blocksWritesUntilCleared = true
            loaded = true
            throw HistoryError.oversizedFile
        }
        guard let root = try? JSONSerialization.jsonObject(with: data) else {
            recoveryNotice = "Signing history could not be decoded. It was left untouched; clear it explicitly to replace it."
            blocksWritesUntilCleared = true
            loaded = true
            throw HistoryError.corruptDocument
        }

        let rows: [Any]
        let needsMigration: Bool
        if let envelope = root as? [String: Any] {
            guard let version = envelope["schemaVersion"] as? Int else {
                recoveryNotice = "Signing history has an unknown format and was left untouched."
                blocksWritesUntilCleared = true
                loaded = true
                throw HistoryError.corruptDocument
            }
            guard version == Self.schemaVersion else {
                recoveryNotice = "Signing history uses an unsupported format and was left untouched."
                blocksWritesUntilCleared = true
                loaded = true
                throw HistoryError.unsupportedVersion
            }
            guard let values = envelope["records"] as? [Any] else {
                recoveryNotice = "Signing history has malformed records and was left untouched."
                blocksWritesUntilCleared = true
                loaded = true
                throw HistoryError.corruptDocument
            }
            rows = values
            needsMigration = false
        } else if let legacyRows = root as? [Any] {
            rows = legacyRows
            needsMigration = true
        } else {
            recoveryNotice = "Signing history has an unsupported structure and was left untouched."
            blocksWritesUntilCleared = true
            loaded = true
            throw HistoryError.corruptDocument
        }

        var restored: [SigningHistoryRecord] = []
        var skipped = 0
        for row in rows.prefix(Self.maximumRecords * 2) {
            guard JSONSerialization.isValidJSONObject(row),
                let rowData = try? JSONSerialization.data(withJSONObject: row),
                let record = try? JSONDecoder().decode(SigningHistoryRecord.self, from: rowData),
                record.isValid
            else {
                skipped += 1
                continue
            }
            restored.append(record)
        }
        records = Array(restored.sorted { $0.signedAt > $1.signedAt }.prefix(Self.maximumRecords))
        loaded = true
        if skipped > 0 {
            recoveryNotice = "Skipped \(skipped) invalid signing-history entr\(skipped == 1 ? "y" : "ies"); the remaining entries were retained."
        }
        if needsMigration || skipped > 0 || rows.count > Self.maximumRecords {
            try persist()
        }
        return records
    }

    public func snapshot() throws -> [SigningHistoryRecord] {
        if !loaded { _ = try load() }
        return records
    }

    public func statusMessage() -> String? { recoveryNotice }

    public func append(_ record: SigningHistoryRecord) throws {
        guard record.isValid else { throw HistoryError.invalidRecord }
        if !loaded { _ = try load() }
        guard !blocksWritesUntilCleared else { throw HistoryError.corruptDocument }
        let previous = records
        records.removeAll { $0.id == record.id }
        records.insert(record, at: 0)
        records = Array(records.prefix(Self.maximumRecords))
        do {
            try persist()
            recoveryNotice = nil
        } catch {
            records = previous
            throw error
        }
    }

    public func remove(ids: Set<UUID>) throws {
        if !loaded { _ = try load() }
        guard !blocksWritesUntilCleared else { throw HistoryError.corruptDocument }
        let previous = records
        records.removeAll { ids.contains($0.id) }
        do { try persist() } catch {
            records = previous
            throw error
        }
    }

    /// Explicitly clears even a corrupt/unsupported history file.
    public func clear() throws {
        let previousRecords = records
        let previousBlock = blocksWritesUntilCleared
        records = []
        blocksWritesUntilCleared = false
        do {
            // An explicit clear is the recovery path for an oversized but
            // otherwise safe regular history file. Do not follow or replace
            // symlinks; those still require the user to remove the unsafe
            // entry from storage before signing history can be re-enabled.
            try persist(allowOversizedExistingFile: true)
            recoveryNotice = nil
            loaded = true
        } catch {
            records = previousRecords
            blocksWritesUntilCleared = previousBlock
            throw error
        }
    }

    private func validateFile(allowOversized: Bool = false) throws {
        let parent = fileURL.deletingLastPathComponent()
        if FileManager.default.fileExists(atPath: parent.path) {
            let parentValues = try parent.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard parentValues.isDirectory == true, parentValues.isSymbolicLink != true else {
                throw HistoryError.unsafeFile
            }
        }
        let values = try fileURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw HistoryError.unsafeFile
        }
        guard let size = values.fileSize,
            allowOversized || size <= Self.maximumFileBytes
        else {
            throw HistoryError.oversizedFile
        }
    }

    private func persist(allowOversizedExistingFile: Bool = false) throws {
        let envelope = Envelope(
            schemaVersion: Self.schemaVersion,
            records: Array(records.prefix(Self.maximumRecords)))
        let data = try JSONEncoder().encode(envelope)
        guard data.count <= Self.maximumFileBytes else { throw HistoryError.oversizedFile }
        if FileManager.default.fileExists(atPath: fileURL.path) {
            try validateFile(allowOversized: allowOversizedExistingFile)
        }
        try AtomicFileWriter().write(data, to: fileURL)
    }
}
