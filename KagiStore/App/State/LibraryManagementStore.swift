//
//  LibraryManagementStore.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import SwiftUI
import KagiStoreKit

/// Persistent, bounded operation journal plus a read-only inventory of managed
/// package files. Package identity and install state remain owned by the
/// existing LibraryEntry and device reconciliation flow.
@MainActor
final class LibraryManagementStore: ObservableObject {
    enum Operation: String, Codable, CaseIterable, Equatable, Sendable {
        case importPackage, validatePackage, comparePackages, editPackage
        case replacePackage, updatePackage, exportPackage, removePackage, offloadPackage
        case batchOperation, recovery, cleanup
    }

    enum Outcome: String, Codable, Equatable, Sendable {
        case succeeded, failed, skipped, cancelled, interrupted
    }

    struct Record: Codable, Equatable, Identifiable, Sendable {
        let id: UUID
        let operation: Operation
        let outcome: Outcome
        let packageIdentifier: String?
        let packageSHA256: String?
        let timestamp: Date
        let sourceName: String?
        let destinationName: String?
        let provenanceSummary: String?
        let packagePaths: [String]?
        let detail: String
        let retryEligible: Bool
    }

    enum LifecycleFlag: String, CaseIterable, Equatable, Sendable {
        case retained, validated, invalid, modifiedOrRepacked, offloaded
        case replacementCandidate, supersededArchived, missingUnavailable
        case duplicateContent, updateAvailable
    }

    struct LifecycleItem: Identifiable, Equatable, Sendable {
        let bundleIdentifier: String
        let packageName: String
        let flags: [LifecycleFlag]
        let packageSHA256: String?
        let byteCount: Int64?
        let validationSummary: String?
        var id: String { bundleIdentifier }
    }

    struct StorageFile: Identifiable, Equatable, Sendable {
        enum Role: String, Equatable, Sendable { case retained, archived, orphaned, staging, temporary, export }
        let url: URL
        let name: String
        let role: Role
        let byteCount: Int64
        let modifiedAt: Date?
        let packageSHA256: String?
        let cleanupEligible: Bool
        var id: String { url.standardizedFileURL.path }
    }

    struct DuplicateGroup: Identifiable, Equatable, Sendable {
        let packageSHA256: String
        let files: [StorageFile]
        var id: String { packageSHA256 }
        var duplicateBytes: Int64 {
            files.dropFirst().reduce(Int64.zero) { SelfAdd.saturating($0, $1.byteCount) }
        }
    }

    struct Snapshot: Equatable, Sendable {
        let scannedAt: Date
        let files: [StorageFile]
        let lifecycle: [LifecycleItem]
        let duplicateGroups: [DuplicateGroup]
        let totalBytes: Int64
        let retainedBytes: Int64
        let archivedBytes: Int64
        let exportBytes: Int64
        let stagingBytes: Int64
        let orphanBytes: Int64
        let omittedFileCount: Int
        let digestOmittedCount: Int
        let scanWarnings: [String]
    }

    @Published private(set) var records: [Record] = []
    @Published private(set) var snapshot: Snapshot?
    @Published private(set) var isScanning = false
    @Published private(set) var persistenceError: String?
    @Published private(set) var scanError: String?

    nonisolated private static let maximumRecords = 500
    nonisolated private static let maximumHistoryBytes = 5 * 1_024 * 1_024
    nonisolated private static let maximumScannedFiles = 2_000
    nonisolated private static let maximumScannedNodes = 20_000
    nonisolated private static let maximumDigestCount = 256
    nonisolated private static let maximumDigestBytes: Int64 = 8 * 1_024 * 1_024 * 1_024

    let workspaceDirectory: URL
    private let historyURL: URL
    private var historyWritable = true
    private var historyLoaded = false
    private var pendingEntries: [LibraryEntry]?

    init(workspaceDirectory: URL = AppEnvironment.workspaceDirectory, historyURL: URL? = nil) {
        self.workspaceDirectory = workspaceDirectory.standardizedFileURL
        self.historyURL = historyURL ?? workspaceDirectory.appendingPathComponent("library-operations.json")
    }

    func load() {
        guard !historyLoaded else { return }
        historyLoaded = true
        guard FileManager.default.fileExists(atPath: historyURL.path) else { return }
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: historyURL.path)
            guard ((attributes[.size] as? NSNumber)?.intValue ?? 0) <= Self.maximumHistoryBytes else {
                persistenceError = "Library operation history is oversized and was left untouched."
                historyWritable = false
                return
            }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            records = Array(try decoder.decode([Record].self, from: Data(contentsOf: historyURL)).suffix(Self.maximumRecords))
            persistenceError = nil
            historyWritable = true
        } catch {
            persistenceError = "Library operation history could not be read; the original file was preserved."
            historyWritable = false
        }
    }

    @discardableResult
    func record(
        _ operation: Operation, outcome: Outcome,
        packageIdentifier: String? = nil, packageSHA256: String? = nil,
        sourceName: String? = nil, destinationName: String? = nil,
        provenanceSummary: String? = nil, packagePaths: [String]? = nil, detail: String,
        retryEligible: Bool = false, id: UUID = UUID(), timestamp: Date = Date()
    ) -> Record {
        if !historyLoaded { load() }
        let item = Self.sanitized(
            Record(
                id: id, operation: operation, outcome: outcome,
                packageIdentifier: packageIdentifier, packageSHA256: packageSHA256,
                timestamp: timestamp, sourceName: sourceName, destinationName: destinationName,
                provenanceSummary: provenanceSummary, packagePaths: packagePaths,
                detail: detail, retryEligible: retryEligible))
        let previous = records
        records.removeAll { $0.id == id }
        records.append(item)
        records = Array(records.suffix(Self.maximumRecords))
        persist()
        if persistenceError != nil { records = previous }
        return item
    }

    /// Saves a set of events in one atomic history-file replacement. Callers
    /// can compensate their Library-index transaction if this save fails.
    @discardableResult
    func recordBatch(_ additions: [Record]) -> Bool {
        if !historyLoaded { load() }
        guard !additions.isEmpty else { return true }
        let previous = records
        let identifiers = Set(additions.map(\.id))
        records.removeAll { identifiers.contains($0.id) }
        records.append(contentsOf: additions.map(Self.sanitized))
        records = Array(records.suffix(Self.maximumRecords))
        persist()
        guard persistenceError == nil else {
            records = previous
            return false
        }
        return true
    }

    func refresh(entries: [LibraryEntry]) async {
        guard !isScanning else {
            pendingEntries = entries
            return
        }
        isScanning = true
        scanError = nil
        let root = workspaceDirectory
        let recentRecords = records
        let task = Task.detached(priority: .utility) {
            Self.scan(entries: entries, records: recentRecords, workspace: root)
        }
        let result = await task.value
        snapshot = result.snapshot
        scanError = result.error
        isScanning = false
        if let pendingEntries {
            self.pendingEntries = nil
            await refresh(entries: pendingEntries)
        }
    }

    /// Only removes a verified, unreferenced NSFileCoordinator temporary-copy
    /// artifact with its exact `.<UUID>.importing` generated name, older than a day.
    @discardableResult
    func cleanupTemporaryArtifact(fileID: String, entries: [LibraryEntry], now: Date = Date()) -> Bool {
        guard let snapshot,
            let file = snapshot.files.first(where: { $0.id == fileID }),
            file.role == .temporary, file.cleanupEligible,
            Self.isUnder(file.url, directory: workspaceDirectory.appendingPathComponent("IncomingImports")),
            !Self.isReferenced(file.url, entries: entries, records: records),
            let values = try? file.url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey]),
            values.isRegularFile == true, values.isSymbolicLink != true,
            let modifiedAt = values.contentModificationDate,
            now.timeIntervalSince(modifiedAt) >= 24 * 60 * 60,
            Self.isGeneratedTemporaryName(file.url.lastPathComponent)
        else { return false }
        let operationID = UUID()
        _ = record(
            .cleanup, outcome: .interrupted, sourceName: file.name,
            detail: "Temporary artifact cleanup started; inspect the filesystem before retrying.",
            retryEligible: true, id: operationID)
        guard persistenceError == nil else { return false }
        do {
            try FileManager.default.removeItem(at: file.url)
            guard !FileManager.default.fileExists(atPath: file.url.path) else {
                _ = record(
                    .cleanup, outcome: .failed, sourceName: file.name,
                    detail: "Temporary artifact remained after the removal attempt.", retryEligible: true,
                    id: operationID)
                return false
            }
            _ = record(
                .cleanup, outcome: .succeeded, sourceName: file.name,
                detail: "Removed a verified abandoned temporary import-copy artifact.", id: operationID)
            return true
        } catch {
            _ = record(
                .cleanup, outcome: .failed, sourceName: file.name,
                detail: "Temporary artifact removal failed: \(error.localizedDescription)", retryEligible: true,
                id: operationID)
            return false
        }
    }

    /// Explicitly removes one verified orphan after the UI confirmation. Both
    /// current and lineage references are rechecked immediately before removal.
    @discardableResult
    func deleteOrphanedArchive(fileID: String, entries: [LibraryEntry]) -> Bool {
        guard let snapshot,
            let file = snapshot.files.first(where: { $0.id == fileID }),
            file.role == .orphaned, !Self.isReferenced(file.url, entries: entries, records: records),
            Self.isUnder(file.url, directory: workspaceDirectory.appendingPathComponent("Imports"))
                || Self.isUnder(file.url, directory: workspaceDirectory.appendingPathComponent("IPAExports")),
            let values = try? file.url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
            values.isRegularFile == true, values.isSymbolicLink != true,
            let expectedDigest = file.packageSHA256,
            (try? InstallPipeline.artifactSHA256(at: file.url)) == expectedDigest
        else { return false }
        let operationID = UUID()
        _ = record(
            .cleanup, outcome: .interrupted, sourceName: file.name,
            detail: "Confirmed orphan archive cleanup started; inspect the filesystem before retrying.",
            retryEligible: true, id: operationID)
        guard persistenceError == nil else { return false }
        do {
            try FileManager.default.removeItem(at: file.url)
            guard !FileManager.default.fileExists(atPath: file.url.path) else {
                _ = record(
                    .cleanup, outcome: .failed, packageSHA256: file.packageSHA256,
                    sourceName: file.name, detail: "Archive remained after the removal attempt.",
                    retryEligible: true, id: operationID)
                return false
            }
            _ = record(
                .cleanup, outcome: .succeeded, packageSHA256: file.packageSHA256,
                sourceName: file.name, detail: "Removed an explicitly confirmed unreferenced managed archive.",
                id: operationID)
            return true
        } catch {
            _ = record(
                .cleanup, outcome: .failed, packageSHA256: file.packageSHA256,
                sourceName: file.name, detail: "Orphan archive removal failed: \(error.localizedDescription)",
                retryEligible: true, id: operationID)
            return false
        }
    }

    func recordValidation(_ result: IPAPackageIntegrityValidator.Result, entry: LibraryEntry, digest: String?) {
        let outcome: Outcome =
            switch result.status {
            case .valid, .warnings: .succeeded
            case .blocked, .unavailable: .failed
            }
        let messages = result.findings.prefix(8).map(\.message).joined(separator: " · ")
        record(
            .validatePackage, outcome: outcome, packageIdentifier: entry.bundleIdentifier,
            packageSHA256: digest, sourceName: entry.packageURL?.lastPathComponent,
            detail: "Validation status \(result.status.rawValue). "
                + (messages.isEmpty ? "No package findings were reported." : messages),
            retryEligible: outcome == .failed)
    }

    private func persist() {
        guard historyWritable else { return }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(records)
            guard data.count <= Self.maximumHistoryBytes else {
                persistenceError = "Library operation history reached its safe size limit; the previous file remains intact."
                return
            }
            try FileManager.default.createDirectory(at: historyURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: historyURL, options: .atomic)
            persistenceError = nil
        } catch {
            persistenceError = "Library operation history could not be saved; package files were not changed."
        }
    }

    nonisolated private static func scan(
        entries: [LibraryEntry], records: [Record], workspace: URL
    ) -> (snapshot: Snapshot, error: String?) {
        let fm = FileManager.default
        let workspaceResolved = workspace.standardizedFileURL.resolvingSymlinksInPath()
        var directories: [(name: String, url: URL, root: URL)] =
            ["Imports", "IncomingImports", "IPAExports", "Downloads"].map { name in
                (name, workspace.appendingPathComponent(name, isDirectory: true), workspaceResolved)
            }
        if let documents = fm.urls(for: .documentDirectory, in: .userDomainMask).first {
            let documentsRoot = documents.standardizedFileURL.resolvingSymlinksInPath()
            directories.append(("Exports", documents.appendingPathComponent("Exports", isDirectory: true), documentsRoot))
        }
        let currentURLs = Set(entries.compactMap(\.packageURL).map(canonicalPath))
        let lineageURLs = Set(entries.flatMap(\.packageLineage).compactMap(\.packageURL).map(canonicalPath))
        let removedRecords = records.filter {
            $0.operation == .removePackage
                && ($0.outcome == .succeeded || $0.outcome == .interrupted)
        }
        let removedDigests = Set(removedRecords.compactMap(\.packageSHA256))
        let removedPaths = Set(removedRecords.flatMap { $0.packagePaths ?? [] })
        var files: [StorageFile] = []
        var warnings: [String] = []
        var omitted = 0
        var visited = 0
        var digestsUsed = 0
        var digestBytes: Int64 = 0
        var totalBytes: Int64 = 0

        for (folder, directory, allowedRoot) in directories {
            guard fm.fileExists(atPath: directory.path) else { continue }
            guard isUnder(directory, directory: allowedRoot),
                let enumerator = fm.enumerator(
                    at: directory,
                    includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey],
                    options: [])
            else {
                warnings.append("Could not safely enumerate managed \(folder) storage.")
                continue
            }
            while let url = enumerator.nextObject() as? URL {
                visited += 1
                if visited > maximumScannedNodes {
                    warnings.append("Filesystem scan reached the 20,000-node bound; remaining paths are unknown.")
                    break
                }
                guard
                    let values = try? url.resourceValues(forKeys: [
                        .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey,
                    ])
                else {
                    enumerator.skipDescendants()
                    continue
                }
                if values.isSymbolicLink == true {
                    enumerator.skipDescendants()
                    continue
                }
                guard values.isRegularFile == true,
                    isUnder(url, directory: directory), let size = values.fileSize, size >= 0
                else { continue }
                let bytes = Int64(size)
                guard bytes <= Int64.max - totalBytes else {
                    warnings.append("Storage accounting reached its integer limit; remaining sizes are unknown.")
                    enumerator.skipDescendants()
                    continue
                }
                totalBytes = saturatingAdd(totalBytes, bytes)
                guard files.count < maximumScannedFiles else {
                    omitted += 1
                    continue
                }
                let name = url.lastPathComponent
                let path = canonicalPath(url)
                let currentReference = currentURLs.contains(path)
                let historyReference = lineageURLs.contains(path)
                let temporary = folder == "IncomingImports" && isGeneratedTemporaryName(name)
                let isPackage = ["ipa", "tipa"].contains(url.pathExtension.lowercased())
                var digest: String?
                if isPackage, digestsUsed < maximumDigestCount,
                    bytes <= maximumDigestBytes - digestBytes
                {
                    digest = try? InstallPipeline.artifactSHA256(at: url)
                    if digest != nil { digestsUsed += 1; digestBytes += bytes }
                }
                let role: StorageFile.Role
                if temporary {
                    role = .temporary
                } else if folder == "IncomingImports" || folder == "Downloads" {
                    role = .staging
                } else if folder == "Exports" {
                    role = .export
                } else if folder == "IPAExports" && historyReference {
                    role = .archived
                } else if folder == "IPAExports" {
                    role = .orphaned
                } else if currentReference {
                    role = .retained
                } else if historyReference || removedPaths.contains(path)
                    || (digest.map(removedDigests.contains) ?? false)
                {
                    role = .archived
                } else {
                    role = .orphaned
                }
                let cleanupEligible =
                    temporary
                    && (values.contentModificationDate.map { Date().timeIntervalSince($0) >= 24 * 60 * 60 } ?? false)
                    && !currentReference && !historyReference
                files.append(
                    StorageFile(
                        url: url, name: safeName(name) ?? "Package file",
                        role: role, byteCount: bytes, modifiedAt: values.contentModificationDate,
                        packageSHA256: validDigest(digest), cleanupEligible: cleanupEligible))
            }
        }

        let groups = Dictionary(grouping: files.filter { $0.packageSHA256 != nil }, by: { $0.packageSHA256! })
        let duplicates = groups.filter { $0.value.count > 1 }.map { key, values in
            DuplicateGroup(packageSHA256: key, files: values.sorted { $0.url.path < $1.url.path })
        }.sorted { $0.packageSHA256 < $1.packageSHA256 }
        let duplicateDigests = Set(duplicates.map(\.packageSHA256))
        let validationRecords = records.filter { $0.operation == .validatePackage }
        let validations = Dictionary(
            grouping: validationRecords.filter { $0.packageSHA256 != nil },
            by: { "\($0.packageIdentifier ?? "")|\($0.packageSHA256 ?? "")" }
        )
        .compactMapValues { $0.max { $0.timestamp < $1.timestamp } }
        let latestValidationByPackage = Dictionary(
            grouping: validationRecords.compactMap { record in
                record.packageIdentifier.map { ($0, record) }
            }, by: \.0
        ).compactMapValues { values in
            values.map(\.1).max { $0.timestamp < $1.timestamp }
        }

        let lifecycle = entries.map { entry -> LifecycleItem in
            guard let url = entry.packageURL, url.isFileURL,
                let file = files.first(where: { canonicalPath($0.url) == canonicalPath(url) })
            else {
                return LifecycleItem(
                    bundleIdentifier: safeText(entry.bundleIdentifier, limit: 256) ?? "Unknown package",
                    packageName: safeText(entry.name, limit: 160) ?? "Package",
                    flags: entry.isOffloaded ? [.offloaded] : [.missingUnavailable],
                    packageSHA256: nil, byteCount: nil,
                    validationSummary: entry.isOffloaded
                        ? "The local IPA was intentionally offloaded; source provenance and installed-device facts remain in the Library."
                        : "Retained package file is missing or outside managed storage.")
            }
            var flags: [LifecycleFlag] = [.retained]
            if let digest = file.packageSHA256 {
                let expected = entry.packageLineage.last(where: {
                    $0.packageURL.map(canonicalPath) == canonicalPath(url)
                })?.packageSHA256
                let latestValidatedDigest = latestValidationByPackage[entry.bundleIdentifier]?.packageSHA256
                if (expected != nil && expected != digest)
                    || (latestValidatedDigest != nil && latestValidatedDigest != digest)
                {
                    flags.append(.modifiedOrRepacked)
                }
                if duplicateDigests.contains(digest) { flags.append(.duplicateContent) }
                if let validation = validations["\(entry.bundleIdentifier)|\(digest)"] {
                    if validation.outcome == .succeeded {
                        flags.append(.validated)
                    } else if validation.detail.lowercased().contains("blocked") {
                        flags.append(.invalid)
                    } else {
                        flags.append(.missingUnavailable)
                    }
                }
            }
            if entry.packageLineage.contains(where: {
                $0.packageURL.map(canonicalPath).map { $0 != canonicalPath(url) } ?? false
            }) {
                flags.append(.supersededArchived)
            }
            if entry.hasUpdate { flags.append(.updateAvailable) }
            let summary = file.packageSHA256.flatMap { digest in
                validations["\(entry.bundleIdentifier)|\(digest)"].map {
                    "Last validation: \($0.outcome.rawValue). \($0.detail)"
                }
            }
            return LifecycleItem(
                bundleIdentifier: safeText(entry.bundleIdentifier, limit: 256) ?? "Unknown package",
                packageName: safeText(entry.name, limit: 160) ?? "Package", flags: flags,
                packageSHA256: file.packageSHA256, byteCount: file.byteCount, validationSummary: summary)
        }.sorted { $0.packageName.localizedCaseInsensitiveCompare($1.packageName) == .orderedAscending }

        func roleBytes(_ role: StorageFile.Role) -> Int64 {
            files.filter { $0.role == role }.reduce(Int64.zero) { saturatingAdd($0, $1.byteCount) }
        }
        let snapshot = Snapshot(
            scannedAt: Date(), files: files.sorted { $0.url.path < $1.url.path },
            lifecycle: lifecycle, duplicateGroups: duplicates, totalBytes: totalBytes,
            retainedBytes: roleBytes(.retained), archivedBytes: roleBytes(.archived),
            exportBytes: roleBytes(.export),
            stagingBytes: saturatingAdd(roleBytes(.staging), roleBytes(.temporary)),
            orphanBytes: roleBytes(.orphaned), omittedFileCount: omitted,
            digestOmittedCount: files.filter {
                ["ipa", "tipa"].contains($0.url.pathExtension.lowercased()) && $0.packageSHA256 == nil
            }.count, scanWarnings: warnings)
        return (snapshot, nil)
    }

    nonisolated private static func sanitized(_ record: Record) -> Record {
        Record(
            id: record.id, operation: record.operation, outcome: record.outcome,
            packageIdentifier: safeText(record.packageIdentifier, limit: 256),
            packageSHA256: validDigest(record.packageSHA256), timestamp: record.timestamp,
            sourceName: safeName(record.sourceName), destinationName: safeName(record.destinationName),
            provenanceSummary: safeText(record.provenanceSummary, limit: 512),
            packagePaths: Array((record.packagePaths ?? []).prefix(100).map { safeText($0, limit: 1_024) ?? "" }.filter { !$0.isEmpty }),
            detail: safeText(StoreLog.redact(record.detail), limit: 768) ?? "No additional details.",
            retryEligible: record.retryEligible)
    }

    nonisolated private static func isReferenced(
        _ url: URL, entries: [LibraryEntry], records: [Record]
    ) -> Bool {
        let path = canonicalPath(url)
        let digest =
            ["ipa", "tipa"].contains(url.pathExtension.lowercased())
            ? try? InstallPipeline.artifactSHA256(at: url).lowercased() : nil
        return entries.contains { entry in
            entry.packageURL.map(canonicalPath) == path
                || entry.packageLineage.contains { $0.packageURL.map(canonicalPath) == path }
        }
            || records.contains { record in
                record.packagePaths?.contains { candidate in
                    canonicalPath(URL(fileURLWithPath: candidate)) == path
                } == true || (digest != nil && record.packageSHA256 == digest)
            }
    }

    nonisolated private static func canonicalPath(_ url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path
    }

    nonisolated private static func isUnder(_ url: URL, directory: URL) -> Bool {
        let base = directory.standardizedFileURL.resolvingSymlinksInPath()
        let child = url.standardizedFileURL.resolvingSymlinksInPath()
        return base.isFileURL && child.isFileURL && child.path.hasPrefix(base.path + "/")
    }

    nonisolated private static func isGeneratedTemporaryName(_ name: String) -> Bool {
        guard name.hasPrefix("."), name.hasSuffix(".importing") else { return false }
        return UUID(uuidString: String(name.dropFirst().dropLast(".importing".count))) != nil
    }

    nonisolated private static func safeText(_ value: String?, limit: Int) -> String? {
        guard let value else { return nil }
        let bounded = String(
            value.unicodeScalars.prefix(limit).map {
                CharacterSet.controlCharacters.contains($0) ? " " : String($0)
            }.joined())
        return StoreLog.redact(bounded)
    }

    nonisolated private static func safeName(_ value: String?) -> String? {
        guard let value else { return nil }
        return safeText(URL(fileURLWithPath: value).lastPathComponent, limit: 160)
    }

    nonisolated private static func validDigest(_ value: String?) -> String? {
        guard let value, value.count == 64,
            value.unicodeScalars.allSatisfy({ CharacterSet(charactersIn: "0123456789abcdefABCDEF").contains($0) })
        else { return nil }
        return value.lowercased()
    }

    nonisolated private static func saturatingAdd(_ lhs: Int64, _ rhs: Int64) -> Int64 {
        let (sum, overflow) = lhs.addingReportingOverflow(rhs)
        return overflow ? Int64.max : sum
    }
}

private enum SelfAdd {
    static func saturating(_ lhs: Int64, _ rhs: Int64) -> Int64 {
        let (sum, overflow) = lhs.addingReportingOverflow(rhs)
        return overflow ? Int64.max : sum
    }
}
