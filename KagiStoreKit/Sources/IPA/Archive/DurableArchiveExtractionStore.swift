//
//  DurableArchiveExtractionStore.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import CryptoKit
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// A process-recoverable extraction job. Its private staging tree is not
/// exposed as output until every archive member has been checked and the tree
/// has been atomically promoted to the completed location.
public final class DurableArchiveExtractionStore: @unchecked Sendable {
    public enum State: String, Codable, Sendable {
        case prepared
        case extracting
        case paused
        case interrupted
        case readyToCommit
        case completed
        case failed
        case corrupted
    }

    public struct Session: Equatable, Sendable, Identifiable {
        public let id: UUID
        public let sourceName: String
        public let archiveSHA256: String?
        public let completedMembers: Int
        public let totalMembers: Int
        public let state: State
        public let updatedAt: Date
        public let message: String?

        public var progress: Double {
            guard totalMembers > 0 else { return state == .completed ? 1 : 0 }
            return min(1, Double(completedMembers) / Double(totalMembers))
        }
    }

    public struct Result: Sendable {
        public let session: Session
        /// Returned only after complete validation and atomic promotion.
        public let outputDirectory: URL
    }

    public enum ExtractionError: LocalizedError, Equatable {
        case unsupportedSource
        case unsafePrefix
        case unsafeStore
        case sourceTooLarge
        case sourceChanged
        case staleCheckpoint
        case corruptedCheckpoint(String)
        case sessionBusy
        case sessionNotResumable
        case completedOutputInvalid
        case cancelled

        public var errorDescription: String? {
            switch self {
            case .unsupportedSource:
                "Choose a regular IPA, TIPA, or ZIP file."
            case .unsafePrefix:
                "The selected archive path prefix is unsafe."
            case .unsafeStore:
                "The extraction workspace is unsafe or unavailable."
            case .sourceTooLarge:
                "The source archive exceeds the extraction input limit."
            case .sourceChanged:
                "The source archive changed while it was being staged. Start a new extraction."
            case .staleCheckpoint:
                "The saved extraction no longer matches its source archive. Discard it and start again."
            case .corruptedCheckpoint(let reason):
                "The saved extraction checkpoint is invalid: \(reason)"
            case .sessionBusy:
                "This extraction is already active."
            case .sessionNotResumable:
                "This extraction is not in a resumable state."
            case .completedOutputInvalid:
                "The completed extraction failed final validation and is not available."
            case .cancelled:
                "Extraction was cancelled. Completed members are retained only for an explicit resume."
            }
        }
    }

    private struct SourceIdentity: Codable, Equatable {
        var sourceLocatorSHA256: String
        var sourceName: String
        var sourceByteCount: Int64
        var sourceModifiedAt: Date?
        var sourceResourceIdentifier: String?
        var archiveSHA256: String
        var snapshotByteCount: Int64
    }

    private struct Checkpoint: Codable {
        static let currentVersion = 2
        var version: Int
        var id: UUID
        var destinationPathSHA256: String?
        var destinationFileIdentifier: String?
        var source: SourceIdentity
        var prefix: String
        var planSHA256: String
        var totalMembers: Int
        var completedNames: [String]
        var state: State
        var createdAt: Date
        var updatedAt: Date
        var message: String?
    }

    private struct PlanEntry: Codable {
        var name: String
        var compressedSize: Int64
        var uncompressedSize: Int64
        var checksum: UInt32
        var compressionMethod: UInt16
        var localHeaderOffset: UInt64
        var externalAttributes: UInt32
        var isDirectory: Bool
        var isSymbolicLink: Bool
    }

    private static let checkpointName = "checkpoint.json"
    private static let snapshotName = "source.snapshot"
    private static let stagingName = "staging"
    private static let outputName = "output"
    private static let maximumArchiveBytes: Int64 = 8 * 1_024 * 1_024 * 1_024
    private static let maximumCheckpointBytes = 64 * 1_024 * 1_024

    public let rootDirectory: URL
    public let limits: ArchiveExtractionLimits

    private let fileManager = FileManager.default
    private let lock = NSLock()
    private var activeControls: [UUID: ArchiveExtractionControl] = [:]
    private var activeJournals: [UUID: CheckpointJournal] = [:]
    private var discardWhenStopped: Set<UUID> = []

    /// Advisory kernel lock held for the lifetime of a run. Unlike the
    /// in-memory control map, this also excludes a second store instance or
    /// process from mutating the same session at once.
    private final class SessionLease {
        private let descriptor: Int32

        init(directory: URL) throws {
            let lockURL = directory.appendingPathComponent("session.lock")
            let fd = open(lockURL.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, mode_t(0o600))
            guard fd >= 0 else { throw ExtractionError.unsafeStore }
            var info = stat()
            guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
                _ = close(fd)
                throw ExtractionError.unsafeStore
            }
            guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
                let lockError = errno
                _ = close(fd)
                if lockError == EWOULDBLOCK || lockError == EAGAIN {
                    throw ExtractionError.sessionBusy
                }
                throw ExtractionError.unsafeStore
            }
            descriptor = fd
        }

        deinit {
            _ = flock(descriptor, LOCK_UN)
            _ = close(descriptor)
        }
    }

    public init(
        rootDirectory: URL,
        limits: ArchiveExtractionLimits = .standard
    ) throws {
        guard rootDirectory.isFileURL else { throw ExtractionError.unsafeStore }
        self.rootDirectory = rootDirectory.standardizedFileURL
        self.limits = limits
        try fileManager.createDirectory(
            at: self.rootDirectory, withIntermediateDirectories: true)
        guard Self.isDirectory(self.rootDirectory) else { throw ExtractionError.unsafeStore }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutableRoot = self.rootDirectory
        try? mutableRoot.setResourceValues(values)
    }

    /// Creates an app-owned immutable snapshot of the selected archive. This
    /// avoids relying on a security-scoped document URL after relaunch.
    public func prepare(
        from sourceURL: URL,
        prefix: String = "",
        control: ArchiveExtractionControl = ArchiveExtractionControl(),
        onCopyProgress: (@Sendable (Int64, Int64) -> Void)? = nil
    ) throws -> Session {
        guard Self.isSafePrefix(prefix) else { throw ExtractionError.unsafePrefix }
        let identityBefore = try Self.sourceIdentity(for: sourceURL)
        guard identityBefore.sourceByteCount <= Self.maximumArchiveBytes else {
            throw ExtractionError.sourceTooLarge
        }
        let id = UUID()
        let creating = rootDirectory.appendingPathComponent(
            ".creating-\(id.uuidString)", isDirectory: true)
        let finalDirectory = sessionDirectory(id)
        try fileManager.createDirectory(at: creating, withIntermediateDirectories: false)
        do {
            let creatingLease = try SessionLease(directory: creating)
            defer { _ = creatingLease }
            let partial = creating.appendingPathComponent("source.partial")
            guard fileManager.createFile(atPath: partial.path, contents: nil) else {
                throw ExtractionError.unsafeStore
            }
            let input = try FileHandle(forReadingFrom: sourceURL)
            let output = try FileHandle(forWritingTo: partial)
            defer { try? input.close(); try? output.close() }
            var hasher = SHA256()
            var copied: Int64 = 0
            while let bytes = try input.read(upToCount: 1024 * 1024), !bytes.isEmpty {
                if control.isCancelled { throw ExtractionError.cancelled }
                let (next, overflow) = copied.addingReportingOverflow(Int64(bytes.count))
                guard !overflow, next <= Self.maximumArchiveBytes else {
                    throw ExtractionError.sourceTooLarge
                }
                try output.write(contentsOf: bytes)
                hasher.update(data: bytes)
                copied = next
                onCopyProgress?(copied, identityBefore.sourceByteCount)
            }
            try output.synchronize()
            try input.close()
            try output.close()
            guard copied == identityBefore.sourceByteCount,
                try Self.sourceIdentity(for: sourceURL) == identityBefore
            else { throw ExtractionError.sourceChanged }
            let digest = Self.hex(hasher.finalize())
            let snapshot = creating.appendingPathComponent(Self.snapshotName)
            try fileManager.moveItem(at: partial, to: snapshot)
            let reader = try FileBackedZipArchiveReader(contentsOf: snapshot)
            let plan = try Self.planDigest(reader.entries, prefix: prefix)
            let totalMembers = Self.memberNames(reader.entries, prefix: prefix).count
            let identity = SourceIdentity(
                sourceLocatorSHA256: identityBefore.sourceLocatorSHA256,
                sourceName: identityBefore.sourceName,
                sourceByteCount: identityBefore.sourceByteCount,
                sourceModifiedAt: identityBefore.sourceModifiedAt,
                sourceResourceIdentifier: identityBefore.sourceResourceIdentifier,
                archiveSHA256: digest,
                snapshotByteCount: copied)
            let now = Date()
            let checkpoint = Checkpoint(
                version: Checkpoint.currentVersion,
                id: id,
                destinationPathSHA256: Self.pathFingerprint(finalDirectory),
                destinationFileIdentifier: Self.fileResourceIdentifier(creating),
                source: identity,
                prefix: prefix,
                planSHA256: plan,
                totalMembers: totalMembers,
                completedNames: [],
                state: .prepared,
                createdAt: now,
                updatedAt: now,
                message: nil)
            try Self.writeCheckpoint(checkpoint, in: creating)
            try fileManager.createDirectory(
                at: creating.appendingPathComponent(Self.stagingName, isDirectory: true),
                withIntermediateDirectories: false)
            try fileManager.moveItem(at: creating, to: finalDirectory)
            return Self.session(from: checkpoint)
        } catch {
            try? fileManager.removeItem(at: creating)
            throw error
        }
    }

    /// Runs a new or recovered job. Calling this in a new process works from
    /// the verified app-owned snapshot and durable per-member checkpoint.
    public func run(
        _ id: UUID,
        control: ArchiveExtractionControl = ArchiveExtractionControl(),
        onProgress: (@Sendable (Session) -> Void)? = nil
    ) throws -> Result {
        lock.lock()
        guard activeControls[id] == nil else {
            lock.unlock()
            throw ExtractionError.sessionBusy
        }
        activeControls[id] = control
        lock.unlock()

        let sessionRoot = sessionDirectory(id)
        let lease: SessionLease
        do {
            guard Self.isDirectory(sessionRoot) else { throw ExtractionError.unsafeStore }
            lease = try SessionLease(directory: sessionRoot)
        } catch {
            lock.lock()
            activeControls.removeValue(forKey: id)
            lock.unlock()
            throw error
        }
        defer {
            lock.lock()
            activeControls.removeValue(forKey: id)
            activeJournals.removeValue(forKey: id)
            let discard = discardWhenStopped.remove(id) != nil
            lock.unlock()
            if discard { try? fileManager.removeItem(at: sessionDirectory(id)) }
            _ = lease
        }

        var checkpoint = try loadCheckpoint(id)
        guard [.prepared, .paused, .interrupted, .extracting, .readyToCommit].contains(checkpoint.state) else {
            throw ExtractionError.sessionNotResumable
        }
        guard Self.isDirectory(sessionRoot) else { throw ExtractionError.unsafeStore }
        let sourceSnapshot = sessionRoot.appendingPathComponent(Self.snapshotName)
        let snapshotSize = try Self.regularFileSize(sourceSnapshot)
        guard snapshotSize == checkpoint.source.snapshotByteCount,
            try Self.sha256(sourceSnapshot) == checkpoint.source.archiveSHA256
        else {
            checkpoint.state = .corrupted
            checkpoint.message = "Source snapshot fingerprint mismatch"
            try Self.writeCheckpoint(checkpoint, in: sessionRoot)
            throw ExtractionError.staleCheckpoint
        }
        let reader = try FileBackedZipArchiveReader(contentsOf: sourceSnapshot)
        guard try Self.planDigest(reader.entries, prefix: checkpoint.prefix) == checkpoint.planSHA256,
            Self.memberNames(reader.entries, prefix: checkpoint.prefix).count == checkpoint.totalMembers
        else {
            checkpoint.state = .corrupted
            checkpoint.message = "Archive directory does not match the saved extraction plan"
            try Self.writeCheckpoint(checkpoint, in: sessionRoot)
            throw ExtractionError.staleCheckpoint
        }

        if checkpoint.state == .readyToCommit,
            fileManager.fileExists(atPath: sessionRoot.appendingPathComponent(Self.outputName).path)
        {
            do {
                try Self.validateCompletedTree(
                    at: sessionRoot.appendingPathComponent(Self.outputName),
                    entries: reader.entries,
                    prefix: checkpoint.prefix,
                    completedNames: Set(checkpoint.completedNames),
                    totalMembers: checkpoint.totalMembers)
                checkpoint.state = .completed
                checkpoint.updatedAt = Date()
                try Self.writeCheckpoint(checkpoint, in: sessionRoot)
                return Result(
                    session: Self.session(from: checkpoint),
                    outputDirectory: sessionRoot.appendingPathComponent(Self.outputName, isDirectory: true))
            } catch {
                checkpoint.state = .corrupted
                checkpoint.message = "The promoted output failed validation"
                try Self.writeCheckpoint(checkpoint, in: sessionRoot)
                throw ExtractionError.completedOutputInvalid
            }
        }

        guard checkpoint.state != .completed else {
            throw ExtractionError.sessionNotResumable
        }
        let staging = sessionRoot.appendingPathComponent(Self.stagingName, isDirectory: true)
        if !fileManager.fileExists(atPath: staging.path) {
            try fileManager.createDirectory(at: staging, withIntermediateDirectories: false)
        }
        guard Self.isDirectory(staging) else {
            checkpoint.state = .corrupted
            checkpoint.message = "Staging destination is missing, replaced, or unsafe"
            checkpoint.updatedAt = Date()
            try Self.writeCheckpoint(checkpoint, in: sessionRoot)
            throw ExtractionError.unsafeStore
        }
        var journal: CheckpointJournal?
        do {
            try Self.removeUncheckpointedFiles(
                in: staging,
                entries: reader.entries,
                prefix: checkpoint.prefix,
                completedNames: Set(checkpoint.completedNames))
            lock.lock()
            checkpoint.state = control.isPaused ? .paused : .extracting
            checkpoint.message = control.isPaused ? "Paused by user" : nil
            checkpoint.updatedAt = Date()
            let activeJournal: CheckpointJournal
            do {
                try Self.writeCheckpoint(checkpoint, in: sessionRoot)
                activeJournal = CheckpointJournal(directory: sessionRoot, initial: checkpoint)
                activeJournals[id] = activeJournal
                lock.unlock()
            } catch {
                lock.unlock()
                throw error
            }
            journal = activeJournal
            onProgress?(Self.session(from: checkpoint))

            try reader.resumeExtraction(
                prefix: checkpoint.prefix,
                to: staging,
                completedEntryNames: Set(checkpoint.completedNames),
                limits: limits,
                control: control,
                onEntryProgress: { done, total in
                    activeJournal.updateProgress(done: done, total: total)
                    onProgress?(activeJournal.session)
                },
                onEntryCompleted: { name in
                    try activeJournal.markCompleted(name)
                    onProgress?(activeJournal.session)
                })
            guard !control.isCancelled else { throw CancellationError() }
            guard try Self.sha256(sourceSnapshot) == checkpoint.source.archiveSHA256 else {
                throw ExtractionError.sourceChanged
            }
            checkpoint = activeJournal.checkpoint
            let expected = Set(Self.memberNames(reader.entries, prefix: checkpoint.prefix))
            guard Set(checkpoint.completedNames) == expected else {
                throw ExtractionError.corruptedCheckpoint("Not every regular member was committed")
            }
            try Self.validateCompletedTree(
                at: staging, entries: reader.entries, prefix: checkpoint.prefix,
                completedNames: expected, totalMembers: checkpoint.totalMembers)
            checkpoint.state = .readyToCommit
            checkpoint.updatedAt = Date()
            try Self.writeCheckpoint(checkpoint, in: sessionRoot)
            let output = sessionRoot.appendingPathComponent(Self.outputName, isDirectory: true)
            guard !fileManager.fileExists(atPath: output.path) else {
                throw ExtractionError.corruptedCheckpoint("Completed output path already exists")
            }
            try fileManager.moveItem(at: staging, to: output)
            checkpoint.state = .completed
            checkpoint.updatedAt = Date()
            try Self.writeCheckpoint(checkpoint, in: sessionRoot)
            return Result(
                session: Self.session(from: checkpoint),
                outputDirectory: output)
        } catch {
            if let journal, checkpoint.state == .extracting || checkpoint.state == .paused {
                checkpoint = journal.checkpoint
            }
            lock.lock()
            let discard = discardWhenStopped.contains(id)
            lock.unlock()
            if discard {
                try? fileManager.removeItem(at: sessionRoot)
            } else if control.isPaused {
                checkpoint.state = .paused
                checkpoint.message = "Paused by user"
                checkpoint.updatedAt = Date()
                try? Self.writeCheckpoint(checkpoint, in: sessionRoot)
            } else if error is CancellationError || error as? FileBackedZipArchiveReader.ReaderError == .cancelled {
                checkpoint.state = .interrupted
                checkpoint.message = "Cancelled; verified completed members are saved"
                checkpoint.updatedAt = Date()
                try? Self.writeCheckpoint(checkpoint, in: sessionRoot)
            } else if checkpoint.state == .readyToCommit || checkpoint.state == .completed {
                // The verified staging tree or renamed output can be checked
                // again on resume. Never downgrade a recoverable commit to a
                // terminal failure because a checkpoint write was interrupted.
                let outputExists = fileManager.fileExists(
                    atPath: sessionRoot.appendingPathComponent(Self.outputName).path)
                checkpoint.state = .readyToCommit
                checkpoint.message = outputExists
                    ? "Final checkpoint update is pending"
                    : "Verified staging commit is pending"
                checkpoint.updatedAt = Date()
                try? Self.writeCheckpoint(checkpoint, in: sessionRoot)
            } else {
                checkpoint.state = .failed
                checkpoint.message = String(describing: error)
                checkpoint.updatedAt = Date()
                try? Self.writeCheckpoint(checkpoint, in: sessionRoot)
            }
            throw error
        }
    }

    /// Returns the immutable app-owned archive snapshot after fingerprint validation.
    /// This is used to complete a Library import after a relaunch, not to replace
    /// the user's selected source file.
    public func sourceArchive(for id: UUID) throws -> URL {
        let checkpoint = try loadCheckpoint(id)
        let snapshot = sessionDirectory(id).appendingPathComponent(Self.snapshotName)
        guard try Self.regularFileSize(snapshot) == checkpoint.source.snapshotByteCount,
            try Self.sha256(snapshot) == checkpoint.source.archiveSHA256
        else { throw ExtractionError.staleCheckpoint }
        return snapshot
    }

    /// Returns a completed result only after rechecking its checkpoint, source
    /// fingerprint, extraction plan, paths, sizes and CRC values.
    public func completedOutput(for id: UUID) throws -> URL {
        let checkpoint = try loadCheckpoint(id)
        guard checkpoint.state == .completed else { throw ExtractionError.sessionNotResumable }
        let directory = sessionDirectory(id)
        let snapshot = directory.appendingPathComponent(Self.snapshotName)
        guard try Self.regularFileSize(snapshot) == checkpoint.source.snapshotByteCount,
            try Self.sha256(snapshot) == checkpoint.source.archiveSHA256
        else { throw ExtractionError.staleCheckpoint }
        let reader = try FileBackedZipArchiveReader(contentsOf: snapshot)
        guard try Self.planDigest(reader.entries, prefix: checkpoint.prefix) == checkpoint.planSHA256 else {
            throw ExtractionError.staleCheckpoint
        }
        let output = directory.appendingPathComponent(Self.outputName, isDirectory: true)
        do {
            try Self.validateCompletedTree(
                at: output,
                entries: reader.entries,
                prefix: checkpoint.prefix,
                completedNames: Set(checkpoint.completedNames),
                totalMembers: checkpoint.totalMembers)
        } catch {
            throw ExtractionError.completedOutputInvalid
        }
        return output
    }

    public func pause(_ id: UUID) {
        lock.lock()
        let control = activeControls[id]
        let journal = activeJournals[id]
        lock.unlock()
        control?.pause()
        if let journal {
            journal.updateState(to: .paused, message: "Paused by user")
        } else {
            try? updateState(id, to: .paused, message: "Paused by user")
        }
    }

    public func resume(_ id: UUID) {
        lock.lock()
        let control = activeControls[id]
        let journal = activeJournals[id]
        lock.unlock()
        if let journal {
            journal.updateState(to: .extracting, message: nil)
        } else {
            try? updateState(id, to: .extracting, message: nil)
        }
        control?.resume()
    }

    /// Cancels an active run and removes its private data after the worker has
    /// reached a safe member boundary. An inactive session is removed now.
    public func cancelAndDiscard(_ id: UUID) {
        lock.lock()
        let control = activeControls[id]
        if control != nil { discardWhenStopped.insert(id) }
        lock.unlock()
        if let control {
            control.cancel()
        } else {
            let directory = sessionDirectory(id)
            guard Self.isDirectory(directory),
                let lease = try? SessionLease(directory: directory)
            else { return }
            try? fileManager.removeItem(at: directory)
            _ = lease
        }
    }

    /// Explicit user cleanup for a paused, interrupted, failed, or completed job.
    public func discard(_ id: UUID) throws {
        lock.lock()
        let active = activeControls[id] != nil
        lock.unlock()
        guard !active else { throw ExtractionError.sessionBusy }
        let directory = sessionDirectory(id)
        guard Self.isDirectory(directory) else { throw ExtractionError.unsafeStore }
        let lease = try SessionLease(directory: directory)
        try fileManager.removeItem(at: directory)
        _ = lease
    }

    /// Reconstructs session state from disk. Persisted `extracting` jobs become
    /// `interrupted` when no in-process worker owns their identifier.
    public func sessions() throws -> [Session] {
        guard Self.isDirectory(rootDirectory) else { throw ExtractionError.unsafeStore }
        let directories = try fileManager.contentsOfDirectory(
            at: rootDirectory,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles])
        var result: [Session] = []
        for directory in directories {
            guard let id = UUID(uuidString: directory.lastPathComponent),
                Self.isDirectory(directory)
            else { continue }
            do {
                var checkpoint = try loadCheckpoint(id)
                lock.lock()
                let active = activeControls[id] != nil
                lock.unlock()
                if checkpoint.state == .extracting && !active {
                    do {
                        // Only declare an interrupted worker after obtaining its
                        // kernel lease; another process may still own this run.
                        let recoveryLease = try SessionLease(directory: directory)
                        checkpoint.state = .interrupted
                        checkpoint.message = "The previous process ended before extraction completed"
                        checkpoint.updatedAt = Date()
                        try Self.writeCheckpoint(checkpoint, in: directory)
                        _ = recoveryLease
                    } catch ExtractionError.sessionBusy {
                        // Active in another store instance/process: leave it alone.
                    }
                }
                result.append(Self.session(from: checkpoint))
            } catch {
                result.append(Session(
                    id: id, sourceName: "Unknown archive", archiveSHA256: nil,
                    completedMembers: 0, totalMembers: 0, state: .corrupted,
                    updatedAt: Date(), message: "Checkpoint cannot be read: \(error.localizedDescription)"))
            }
        }
        return result.sorted { $0.updatedAt > $1.updatedAt }
    }

    /// Removes abandoned pre-checkpoint copies and stale partial files created
    /// by this service only. Recoverable sessions are never age-pruned here.
    public func cleanupAbandonedData(olderThan age: TimeInterval = 24 * 60 * 60) throws {
        let cutoff = Date().addingTimeInterval(-age)
        for url in try fileManager.contentsOfDirectory(at: rootDirectory, includingPropertiesForKeys: [.contentModificationDateKey, .isSymbolicLinkKey]) {
            guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isSymbolicLinkKey]),
                values.isSymbolicLink != true,
                (values.contentModificationDate ?? .distantFuture) < cutoff
            else { continue }
            if url.lastPathComponent.hasPrefix(".creating-"),
                Self.isDirectory(url),
                let lease = try? SessionLease(directory: url)
            {
                try? fileManager.removeItem(at: url)
                _ = lease
            }
        }
    }

    private func updateState(_ id: UUID, to state: State, message: String?) throws {
        var checkpoint = try loadCheckpoint(id)
        guard checkpoint.state != .completed && checkpoint.state != .corrupted
            && checkpoint.state != .readyToCommit
        else { return }
        checkpoint.state = state
        checkpoint.message = message
        checkpoint.updatedAt = Date()
        try Self.writeCheckpoint(checkpoint, in: sessionDirectory(id))
    }

    private func loadCheckpoint(_ id: UUID) throws -> Checkpoint {
        let directory = sessionDirectory(id)
        guard Self.isDirectory(directory) else { throw ExtractionError.unsafeStore }
        let url = directory.appendingPathComponent(Self.checkpointName)
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
            values.isRegularFile == true, values.isSymbolicLink != true,
            let attributes = try? fileManager.attributesOfItem(atPath: url.path),
            let size = (attributes[.size] as? NSNumber)?.intValue,
            size > 0, size <= Self.maximumCheckpointBytes,
            let data = try? Data(contentsOf: url),
            let checkpoint = try? JSONDecoder().decode(Checkpoint.self, from: data),
            (checkpoint.version == 1 || checkpoint.version == Checkpoint.currentVersion),
            checkpoint.id == id,
            (checkpoint.version == 1
                || checkpoint.destinationPathSHA256 == Self.pathFingerprint(directory)),
            (checkpoint.destinationFileIdentifier == nil
                || checkpoint.destinationFileIdentifier == Self.fileResourceIdentifier(directory)),
            checkpoint.totalMembers >= 0,
            checkpoint.completedNames.count <= checkpoint.totalMembers,
            Set(checkpoint.completedNames).count == checkpoint.completedNames.count,
            checkpoint.completedNames.allSatisfy({ ArchivePathGuard.isSafe($0) }),
            !checkpoint.source.sourceName.isEmpty,
            checkpoint.source.sourceName.utf8.count <= 512,
            checkpoint.prefix.utf8.count <= 1_024,
            Self.isSafePrefix(checkpoint.prefix),
            checkpoint.source.sourceByteCount >= 0,
            checkpoint.source.sourceByteCount <= Self.maximumArchiveBytes,
            checkpoint.source.snapshotByteCount >= 0,
            checkpoint.source.snapshotByteCount <= Self.maximumArchiveBytes,
            Self.isSHA256(checkpoint.source.archiveSHA256),
            Self.isSHA256(checkpoint.source.sourceLocatorSHA256),
            Self.isSHA256(checkpoint.planSHA256)
        else {
            throw ExtractionError.corruptedCheckpoint("Malformed or incompatible checkpoint metadata")
        }
        return checkpoint
    }

    private func sessionDirectory(_ id: UUID) -> URL {
        rootDirectory.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    private static func session(from checkpoint: Checkpoint) -> Session {
        Session(
            id: checkpoint.id,
            sourceName: checkpoint.source.sourceName,
            archiveSHA256: checkpoint.source.archiveSHA256,
            completedMembers: checkpoint.completedNames.count,
            totalMembers: checkpoint.totalMembers,
            state: checkpoint.state,
            updatedAt: checkpoint.updatedAt,
            message: checkpoint.message)
    }

    private static func memberNames(
        _ entries: [FileBackedZipArchiveReader.Entry], prefix: String
    ) -> [String] {
        entries.filter {
            $0.name.hasPrefix(prefix) && $0.name.count > prefix.count && !$0.isDirectory
                && !$0.name.hasPrefix("__MACOSX/") && !$0.name.contains("/__MACOSX/")
        }.map(\.name)
    }

    private static func planDigest(
        _ entries: [FileBackedZipArchiveReader.Entry], prefix: String
    ) throws -> String {
        let plan = entries.filter {
            $0.name.hasPrefix(prefix) && $0.name.count > prefix.count
                && $0.name != "__MACOSX" && !$0.name.hasPrefix("__MACOSX/")
                && !$0.name.contains("/__MACOSX/")
        }.map {
            PlanEntry(
                name: $0.name, compressedSize: $0.compressedSize,
                uncompressedSize: $0.uncompressedSize, checksum: $0.checksum,
                compressionMethod: $0.compressionMethod,
                localHeaderOffset: $0.localHeaderOffset,
                externalAttributes: $0.externalAttributes,
                isDirectory: $0.isDirectory, isSymbolicLink: $0.isSymbolicLink)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return hex(SHA256.hash(data: try encoder.encode(plan)))
    }

    private static func isSafePrefix(_ prefix: String) -> Bool {
        guard !prefix.contains("\\"), !prefix.contains("//"), !prefix.hasPrefix("/") else {
            return false
        }
        guard !prefix.isEmpty else { return true }
        let path = prefix.hasSuffix("/") ? String(prefix.dropLast()) : prefix
        return ArchivePathGuard.isSafe(path)
    }

    private static func pathFingerprint(_ url: URL) -> String {
        hex(SHA256.hash(data: Data(url.standardizedFileURL.path.utf8)))
    }

    private static func fileResourceIdentifier(_ url: URL) -> String? {
        guard let values = try? url.resourceValues(forKeys: [.fileResourceIdentifierKey]),
            let value = values.fileResourceIdentifier
        else { return nil }
        return String(describing: value)
    }

    private static func sourceIdentity(for url: URL) throws -> SourceIdentity {
        guard url.isFileURL, ["ipa", "tipa", "zip"].contains(url.pathExtension.lowercased()),
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey, .fileResourceIdentifierKey]),
            values.isRegularFile == true, values.isSymbolicLink != true,
            let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
            let size = (attributes[.size] as? NSNumber)?.int64Value,
            size >= 0
        else { throw ExtractionError.unsupportedSource }
        return SourceIdentity(
            sourceLocatorSHA256: hex(SHA256.hash(data: Data(url.standardizedFileURL.path.utf8))),
            sourceName: url.lastPathComponent,
            sourceByteCount: size,
            sourceModifiedAt: values.contentModificationDate,
            sourceResourceIdentifier: values.fileResourceIdentifier.map { String(describing: $0) },
            archiveSHA256: "", snapshotByteCount: 0)
    }

    private static func regularFileSize(_ url: URL) throws -> Int64 {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
            values.isRegularFile == true, values.isSymbolicLink != true,
            let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
            let size = (attributes[.size] as? NSNumber)?.int64Value, size >= 0
        else { throw ExtractionError.unsafeStore }
        return size
    }

    private static func sha256(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hex(hasher.finalize())
    }

    private static func hex<D: Sequence>(_ digest: D) -> String where D.Element == UInt8 {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func isSHA256(_ value: String) -> Bool {
        value.count == 64 && value.unicodeScalars.allSatisfy {
            (48...57).contains($0.value) || (97...102).contains($0.value)
        }
    }

    private static func isDirectory(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        else { return false }
        return values.isDirectory == true && values.isSymbolicLink != true
    }

    private static func writeCheckpoint(_ checkpoint: Checkpoint, in directory: URL) throws {
        guard isDirectory(directory) else { throw ExtractionError.unsafeStore }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(checkpoint)
        guard data.count <= maximumCheckpointBytes else {
            throw ExtractionError.corruptedCheckpoint("Checkpoint exceeds its size limit")
        }
        let url = directory.appendingPathComponent(checkpointName)
        try data.write(to: url, options: .atomic)
        let file = try FileHandle(forWritingTo: url)
        try file.synchronize()
        try file.close()
    }

    private static func validateCompletedTree(
        at directory: URL,
        entries: [FileBackedZipArchiveReader.Entry],
        prefix: String,
        completedNames: Set<String>,
        totalMembers: Int
    ) throws {
        guard isDirectory(directory), completedNames.count == totalMembers else {
            throw ExtractionError.completedOutputInvalid
        }
        let expectedFiles = Set(memberNames(entries, prefix: prefix).map {
            String($0.dropFirst(prefix.count))
        })
        var allowedDirectories: Set<String> = []
        var requiredDirectories: Set<String> = []
        for entry in entries where entry.name.hasPrefix(prefix)
            && entry.name.count > prefix.count
            && entry.name != "__MACOSX"
            && !entry.name.hasPrefix("__MACOSX/")
            && !entry.name.contains("/__MACOSX/")
        {
            let relative = String(entry.name.dropFirst(prefix.count))
            let path = entry.isDirectory ? String(relative.dropLast()) : relative
            if entry.isDirectory {
                allowedDirectories.insert(path)
                requiredDirectories.insert(path)
            }
            let components = path.split(separator: "/")
            if components.count > 1 {
                var parent = ""
                for component in components.dropLast() {
                    parent = parent.isEmpty ? String(component) : parent + "/" + component
                    allowedDirectories.insert(parent)
                }
            }
        }
        for entry in entries where entry.isDirectory && entry.name.hasPrefix(prefix)
            && entry.name.count > prefix.count
            && !entry.name.hasPrefix("__MACOSX/")
            && !entry.name.contains("/__MACOSX/")
        {
            let relative = String(entry.name.dropFirst(prefix.count)).dropLast()
            let url = relative.split(separator: "/").reduce(directory.standardizedFileURL) {
                $0.appendingPathComponent(String($1), isDirectory: true)
            }
            guard let values = try? url.resourceValues(
                forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                values.isDirectory == true, values.isSymbolicLink != true
            else { throw ExtractionError.completedOutputInvalid }
        }
        guard try Self.treeContainsOnlyExpectedItems(
            directory,
            files: expectedFiles,
            directories: allowedDirectories,
            requiredDirectories: requiredDirectories)
        else { throw ExtractionError.completedOutputInvalid }
        let reader = try FileBackedZipArchiveReader(contentsOf: directory.deletingLastPathComponent()
            .appendingPathComponent(snapshotName))
        try reader.resumeExtraction(
            prefix: prefix, to: directory,
            completedEntryNames: completedNames,
            limits: ArchiveExtractionLimits(
                maximumEntryCount: .standard.maximumEntryCount,
                maximumEntryBytes: .standard.maximumEntryBytes,
                maximumTotalBytes: .standard.maximumTotalBytes,
                minimumFreeBytes: 0),
            onEntryCompleted: { _ in })
        guard completedNames == Set(memberNames(entries, prefix: prefix)) else {
            throw ExtractionError.completedOutputInvalid
        }
    }

    private static func treeContainsOnlyExpectedItems(
        _ root: URL,
        files: Set<String>,
        directories: Set<String>,
        requiredDirectories: Set<String>
    ) throws -> Bool {
        guard isDirectory(root),
            let enumerator = FileManager.default.enumerator(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey],
                options: [])
        else { return false }
        var actualFiles: Set<String> = []
        var actualDirectories: Set<String> = []
        for case let url as URL in enumerator {
            let values = try url.resourceValues(
                forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey])
            guard values.isSymbolicLink != true else { return false }
            let path = String(url.standardizedFileURL.path.dropFirst(root.standardizedFileURL.path.count + 1))
            if values.isDirectory == true {
                guard directories.contains(path) else { return false }
                actualDirectories.insert(path)
            } else if values.isRegularFile == true {
                guard files.contains(path) else { return false }
                actualFiles.insert(path)
            } else {
                return false
            }
        }
        return files.isSubset(of: actualFiles)
            && requiredDirectories.isSubset(of: actualDirectories)
    }

    private static func removeUncheckpointedFiles(
        in root: URL,
        entries: [FileBackedZipArchiveReader.Entry],
        prefix: String,
        completedNames: Set<String>
    ) throws {
        guard isDirectory(root) else { throw ExtractionError.unsafeStore }
        let expected = Set(entries.filter {
            $0.name.hasPrefix(prefix) && $0.name.count > prefix.count && !$0.isDirectory
                && !$0.name.hasPrefix("__MACOSX/") && !$0.name.contains("/__MACOSX/")
        }.map { String($0.name.dropFirst(prefix.count)) })
        let completed = Set(completedNames.map { String($0.dropFirst(prefix.count)) })
        var filesToRemove: [URL] = []
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey],
            options: [])
        else { throw ExtractionError.unsafeStore }
        for case let url as URL in enumerator {
            let values = try url.resourceValues(
                forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey])
            guard values.isSymbolicLink != true else {
                throw ExtractionError.corruptedCheckpoint("Staging tree contains a symbolic link")
            }
            if values.isDirectory == true { continue }
            guard values.isRegularFile == true else {
                throw ExtractionError.corruptedCheckpoint("Staging tree contains a non-regular member")
            }
            let relative = String(url.standardizedFileURL.path.dropFirst(root.standardizedFileURL.path.count + 1))
            if completed.contains(relative) {
                continue
            } else if expected.contains(relative) {
                filesToRemove.append(url)
            } else if url.lastPathComponent.hasPrefix(".kagistore-extract-")
                && url.pathExtension == "partial"
            {
                filesToRemove.append(url)
            } else {
                throw ExtractionError.corruptedCheckpoint("Staging tree contains an unexpected file")
            }
        }
        for file in filesToRemove { try FileManager.default.removeItem(at: file) }
    }

    private final class CheckpointJournal: @unchecked Sendable {
        private let lock = NSLock()
        private let directory: URL
        private var value: Checkpoint
        var checkpoint: Checkpoint { lock.lock(); defer { lock.unlock() }; return value }
        var session: Session { Self.session(from: checkpoint) }

        init(directory: URL, initial: Checkpoint) {
            self.directory = directory
            self.value = initial
        }

        func updateState(to state: State, message: String?) {
            lock.lock()
            defer { lock.unlock() }
            guard value.state != .completed && value.state != .corrupted
                && value.state != .readyToCommit
            else { return }
            value.state = state
            value.message = message
            value.updatedAt = Date()
            try? Self.writeCheckpoint(value, in: directory)
        }

        func markCompleted(_ name: String) throws {
            lock.lock()
            defer { lock.unlock() }
            guard ArchivePathGuard.isSafe(name), !value.completedNames.contains(name),
                value.completedNames.count < value.totalMembers
            else { throw ExtractionError.corruptedCheckpoint("Invalid or duplicate completed-member record") }
            value.completedNames.append(name)
            value.completedNames.sort()
            value.updatedAt = Date()
            try Self.writeCheckpoint(value, in: directory)
        }

        func updateProgress(done: Int, total: Int) {
            lock.lock()
            defer { lock.unlock() }
            guard total == value.totalMembers, done >= 0, done <= total else { return }
        }

        private static func session(from checkpoint: Checkpoint) -> Session {
            DurableArchiveExtractionStore.session(from: checkpoint)
        }

        private static func writeCheckpoint(_ checkpoint: Checkpoint, in directory: URL) throws {
            try DurableArchiveExtractionStore.writeCheckpoint(checkpoint, in: directory)
        }
    }
}
