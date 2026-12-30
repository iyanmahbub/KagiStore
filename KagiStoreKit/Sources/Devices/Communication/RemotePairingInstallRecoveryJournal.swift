//
//  RemotePairingInstallRecoveryJournal.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Small App Group journal for one direct-device install. A persisted
/// "installing" state is never promoted to success after provider relaunch;
/// it becomes "interrupted" until the host can reconcile it with the live
/// provider or the user verifies the device.
public final class RemotePairingInstallRecoveryJournal: @unchecked Sendable {
    public struct Entry: Codable, Sendable, Equatable {
        public let version: Int
        public let operationID: UUID
        public let deviceUDID: String
        public let stagedFileName: String
        public let artifactSHA256: String
        public let startedAt: Date
        public var state: String
        public var progressFraction: Double
        public var progressStage: String
        public var message: String?
        public var remoteStagingPath: String?

        public init(
            operationID: UUID,
            deviceUDID: String,
            stagedFileName: String,
            artifactSHA256: String,
            startedAt: Date = Date(),
            state: String = "installing",
            progressFraction: Double = 0,
            progressStage: String = "Preparing transfer",
            message: String? = nil,
            remoteStagingPath: String? = nil
        ) {
            version = 1
            self.operationID = operationID
            self.deviceUDID = String(deviceUDID.prefix(160))
            self.stagedFileName = stagedFileName
            self.artifactSHA256 = artifactSHA256.lowercased()
            self.startedAt = startedAt
            self.state = String(state.prefix(24))
            self.progressFraction = min(max(progressFraction, 0), 1)
            self.progressStage = String(progressStage.prefix(80))
            self.message = message.map { String($0.prefix(512)) }
            self.remoteStagingPath = remoteStagingPath
        }
    }

    public enum JournalError: Error, Equatable {
        case unavailable
        case invalidEntry
        case oversized
    }

    private let fileURL: URL
    private let fileManager: FileManager

    public init?(
        appGroupIdentifier: String? = Bundle.main.object(
            forInfoDictionaryKey: "KagiApplicationGroupIdentifier"
        ) as? String,
        fileManager: FileManager = .default
    ) {
        guard let appGroupIdentifier, !appGroupIdentifier.isEmpty,
            let container = fileManager.containerURL(
                forSecurityApplicationGroupIdentifier: appGroupIdentifier
            )
        else { return nil }
        self.fileManager = fileManager
        self.fileURL = container
            .appendingPathComponent("RemotePairing", isDirectory: true)
            .appendingPathComponent("install-recovery.json")
    }

    init(fileURL: URL, fileManager: FileManager = .default) {
        self.fileURL = fileURL
        self.fileManager = fileManager
    }

    public func load() throws -> Entry? {
        let directory = fileURL.deletingLastPathComponent()
        guard fileManager.fileExists(atPath: directory.path) else { return nil }
        let directoryValues = try directory.resourceValues(forKeys: [
            .isDirectoryKey, .isSymbolicLinkKey
        ])
        guard directoryValues.isDirectory == true, directoryValues.isSymbolicLink != true else {
            throw JournalError.invalidEntry
        }
        guard fileManager.fileExists(atPath: fileURL.path) else { return nil }
        let values = try fileURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw JournalError.invalidEntry
        }
        let data = try Data(contentsOf: fileURL)
        guard !data.isEmpty, data.count <= 16_384 else { throw JournalError.oversized }
        let entry = try JSONDecoder().decode(Entry.self, from: data)
        try Self.validate(entry)
        return entry
    }

    public func save(_ entry: Entry) throws {
        try Self.validate(entry)
        let directory = fileURL.deletingLastPathComponent()
        try fileManager.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: Self.fileProtectionAttributes)
        let directoryValues = try directory.resourceValues(forKeys: [
            .isDirectoryKey, .isSymbolicLinkKey
        ])
        guard directoryValues.isDirectory == true, directoryValues.isSymbolicLink != true else {
            throw JournalError.invalidEntry
        }
        let data = try JSONEncoder().encode(entry)
        guard data.count <= 16_384 else { throw JournalError.oversized }
        try data.write(to: fileURL, options: Self.writeOptions)
        #if os(iOS) || os(tvOS) || os(watchOS)
        try fileManager.setAttributes(
            Self.fileProtectionAttributes,
            ofItemAtPath: fileURL.path)
        #endif
    }

    public func clear(operationID: UUID) throws {
        guard let entry = try load(), entry.operationID == operationID else { return }
        try fileManager.removeItem(at: fileURL)
    }

    static func isSafeRemoteStagingPath(_ path: String) -> Bool {
        let prefix = "/PublicStaging/KagiStore-"
        guard path.hasPrefix(prefix), path.hasSuffix(".ipa") else { return false }
        let identifier = path.dropFirst(prefix.count).dropLast(4)
        return UUID(uuidString: String(identifier)) != nil
    }

    private static var fileProtectionAttributes: [FileAttributeKey: Any] {
        #if os(iOS) || os(tvOS) || os(watchOS)
        return [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        #else
        return [:]
        #endif
    }

    private static var writeOptions: Data.WritingOptions {
        #if os(iOS) || os(tvOS) || os(watchOS)
        return [.atomic, .completeFileProtectionUnlessOpen]
        #else
        return [.atomic]
        #endif
    }

    private static func validate(_ entry: Entry) throws {
        let fileName = entry.stagedFileName
        guard entry.version == 1,
            !entry.deviceUDID.isEmpty, entry.deviceUDID.utf8.count <= 160,
            fileName.hasSuffix(".ipa"),
            UUID(uuidString: String(fileName.dropLast(4))) != nil,
            entry.artifactSHA256.utf8.count == 64,
            entry.artifactSHA256.allSatisfy({ $0.isHexDigit }),
            entry.progressFraction.isFinite,
            (0...1).contains(entry.progressFraction),
            ["installing", "cancelling", "installed", "failed", "cancelled", "interrupted"].contains(entry.state),
            entry.remoteStagingPath.map(Self.isSafeRemoteStagingPath) ?? true
        else { throw JournalError.invalidEntry }
    }
}
