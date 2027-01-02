//
//  AppDataArchiveManager.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// An app's data, archived so the app can be removed and later returned.
public struct AppDataArchive: Codable, Sendable, Equatable, Identifiable, Hashable {
    public enum State: String, Codable, Sendable, Equatable {
        /// A verified archive exists; the app is still installed while removal is pending.
        case backingUp
        /// The app was removed after its archive was durably saved: the slot is free.
        case offloaded
        /// The app was reinstalled and its data restored.
        case restored
        /// The restore started and has not finished.
        case reactivating
        /// The restore failed; the archive is still on disk.
        case failed

        public var isUsingASlot: Bool {
            switch self {
            case .restored, .reactivating, .backingUp, .failed: return true
            case .offloaded: return false
            }
        }
    }

    public let bundleIdentifier: String
    public let appName: String
    /// The zip inside the workspace.
    public let archivePath: String
    public let createdAt: Date
    /// How many bytes were archived, for the "this frees N GB" line.
    public let bytes: Int
    public var state: State
    /// The part of the container the archive is allowed to hold. `nil` for an
    /// archive recorded before the rules existed, which is treated as `Documents`.
    public let access: AppDataAccess?
    /// The container-relative paths the archive holds, checked against `access`.
    public let includedPaths: [String]
    /// SHA-256 of the complete ZIP archive, checked before every restore.
    public let archiveSHA256: String?

    public var id: String { bundleIdentifier }

    public init(
        bundleIdentifier: String, appName: String, archivePath: String, createdAt: Date,
        bytes: Int, state: State = .offloaded, access: AppDataAccess? = nil,
        includedPaths: [String] = [], archiveSHA256: String? = nil
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.appName = appName
        self.archivePath = archivePath
        self.createdAt = createdAt
        self.bytes = bytes
        self.state = state
        self.access = access
        self.includedPaths = includedPaths
        self.archiveSHA256 = archiveSHA256
    }

    public var sizeText: String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}

/// Offloading an app to free one of the three free-account slots.
///
/// A free Apple ID holds three sideloaded apps. Offloading takes an app's data
/// into a zip, removes the app, and *says* the data is safe — which is only true
/// while the archive still exists and its hash still matches. Reactivating is
/// therefore a state machine with a failure state that keeps the archive, not a
/// button that deletes something and hopes.
public struct AppDataArchiveManager: Sendable, Equatable {
    /// How many apps a free account may have installed at once.
    public static let freeSlotCount = 3

    public private(set) var archives: [AppDataArchive]
    /// The number of apps currently installed, as the caller last established it.
    public private(set) var installedCount: Int

    public init(archives: [AppDataArchive] = [], installedCount: Int = 0) {
        self.archives = archives
        self.installedCount = max(0, installedCount)
    }

    public var offloaded: [AppDataArchive] { archives.filter { $0.state == .offloaded } }
    public var restoredArchives: [AppDataArchive] { archives.filter { $0.state == .restored } }

    public func archive(for bundleIdentifier: String) -> AppDataArchive? {
        archives.first { $0.bundleIdentifier == bundleIdentifier }
    }

    /// Slots still available, assuming a free account.
    public var freeSlots: Int {
        max(0, Self.freeSlotCount - installedCount)
    }

    /// Whether this app can be installed without offloading something first.
    public var canInstallAnotherApp: Bool { freeSlots > 0 }

    /// How much space offloading every offloadable app would free.
    public var reclaimableBytes: Int {
        archives.filter { $0.state != .offloaded }.reduce(0) { $0 + $1.bytes }
    }

    public enum Failure: Error, LocalizedError, Equatable {
        case alreadyOffloaded(String)
        case noArchive(String)
        case archiveHashMismatch(String)
        case notInstalled(String)
        case slotAlreadyFree(String)
        case restoreInProgress(String)
        case pathsOutsideBackupRoots(String)
        case nothingToArchive(String)

        public var errorDescription: String? {
            switch self {
            case .alreadyOffloaded(let identifier):
                return "\(identifier) is already offloaded; its data is in the archive."
            case .noArchive(let identifier):
                return "There is no data archive for \(identifier)."
            case .archiveHashMismatch(let identifier):
                return
                    "The archive for \(identifier) does not match its recorded hash, so it was not "
                    + "restored."
            case .notInstalled(let identifier):
                return "\(identifier) is not installed, so there is nothing to offload."
            case .slotAlreadyFree(let identifier):
                return "\(identifier) does not occupy a slot right now."
            case .restoreInProgress(let identifier):
                return "\(identifier) is still being reactivated."
            case .pathsOutsideBackupRoots(let paths):
                return "The archive names paths that are outside the app's container: \(paths)."
            case .nothingToArchive(let identifier):
                return
                    "\(identifier) has nothing outside caches to archive, so offloading it would "
                    + "free space and lose data at the same time."
            }
        }
    }

    /// Records a completed offload: the archive exists, the app is gone, one slot
    /// has been freed.
    public mutating func recordOffload(_ archive: AppDataArchive) throws {
        // `self.` because the parameter shadows `archive(for:)`: without it the
        // lookup reads as a call on the value being recorded.
        guard self.archive(for: archive.bundleIdentifier)?.state != .offloaded else {
            throw Failure.alreadyOffloaded(archive.bundleIdentifier)
        }
        guard installedCount > 0 else {
            throw Failure.notInstalled(archive.bundleIdentifier)
        }
        // A manifest is only trusted as far as the rules can check it: paths that
        // escape the container are refused outright, and an archive that would
        // hold nothing but caches is refused too, because that offload would trade
        // the app's data for no space.
        if !archive.includedPaths.isEmpty {
            let partition = AppDataBackupRules.partition(
                archive.includedPaths, access: archive.access ?? .documents)
            guard partition.rejected.isEmpty else {
                throw Failure.pathsOutsideBackupRoots(
                    partition.rejected.prefix(3).joined(separator: ", "))
            }
            guard !partition.included.isEmpty else {
                throw Failure.nothingToArchive(archive.bundleIdentifier)
            }
        }
        archives.removeAll { $0.bundleIdentifier == archive.bundleIdentifier }
        archives.append(archive)
        installedCount -= 1
    }

    /// Starts a reactivation. The slot is only counted as used once the restore
    /// succeeds, so a failure does not leave the account over the limit.
    public mutating func beginReactivation(bundleIdentifier: String) throws {
        guard let index = archives.firstIndex(where: { $0.bundleIdentifier == bundleIdentifier })
        else {
            throw Failure.noArchive(bundleIdentifier)
        }
        guard archives[index].state == .offloaded || archives[index].state == .failed else {
            throw Failure.restoreInProgress(bundleIdentifier)
        }
        archives[index].state = .reactivating
    }

    public mutating func completeReactivation(bundleIdentifier: String) throws {
        guard let index = archives.firstIndex(where: { $0.bundleIdentifier == bundleIdentifier })
        else {
            throw Failure.noArchive(bundleIdentifier)
        }
        guard archives[index].state == .reactivating else {
            throw Failure.restoreInProgress(bundleIdentifier)
        }
        archives[index].state = .restored
        installedCount += 1
    }

    public mutating func failReactivation(bundleIdentifier: String) throws {
        guard let index = archives.firstIndex(where: { $0.bundleIdentifier == bundleIdentifier })
        else {
            throw Failure.noArchive(bundleIdentifier)
        }
        archives[index].state = .failed
    }

    /// Verifies an archive's bytes before a reactivation is trusted.
    public static func verify(
        _ archive: AppDataArchive, bytes: Data, expectedHash: String
    ) throws -> VerifiedArchiveHash {
        do {
            return try VerifiedArchiveHash.verify(bytes, declared: expectedHash)
        } catch {
            throw Failure.archiveHashMismatch(archive.bundleIdentifier)
        }
    }

    /// The row text for an offloaded app.
    public static func offloadSummary(_ archive: AppDataArchive) -> String {
        "\(archive.appName) is offloaded: its data (\(archive.sizeText)) is archived and one of "
            + "the \(freeSlotCount) slots is free."
    }
}
