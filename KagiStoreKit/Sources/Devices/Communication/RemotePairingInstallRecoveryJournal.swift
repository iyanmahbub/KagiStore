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
        public let bundleIdentifier: String?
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
            bundleIdentifier: String? = nil,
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
            self.bundleIdentifier = bundleIdentifier.map { String($0.prefix(255)) }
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
        self.fileURL =
            container
            .appendingPathComponent("RemotePairing", isDirectory: true)
            .appendingPathComponent("install-recovery.json")
    }

    init(fileURL: URL, fileManager: FileManager = .default) {
        self.fileURL = fileURL
        self.fileManager = fileManager
    }

    private struct Payload: Codable {
        let version: Int
        var entries: [Entry]
    }

    public func load() throws -> Entry? {
        try readPayload().entries.max { $0.startedAt < $1.startedAt }
    }

    public func load(deviceUDID: String) throws -> Entry? {
        try readPayload().entries.first {
            $0.deviceUDID.caseInsensitiveCompare(deviceUDID) == .orderedSame
        }
    }

    /// Names of shared IPA transfers that must not be removed by age-based
    /// cleanup. An interrupted operation is intentionally protected because
    /// the provider may not have proved that device-side consumption stopped.
    public func protectedStagedFileNames() throws -> Set<String> {
        Set(
            try readPayload().entries.compactMap { entry in
                ["installing", "cancelling", "interrupted"].contains(entry.state)
                    ? entry.stagedFileName : nil
            })
    }

    public func save(_ entry: Entry) throws {
        try Self.validate(entry)
        var payload = try readPayload()
        if let index = payload.entries.firstIndex(where: {
            $0.deviceUDID.caseInsensitiveCompare(entry.deviceUDID) == .orderedSame
        }) {
            payload.entries[index] = entry
        } else {
            if payload.entries.count >= 16 {
                guard
                    let removableIndex = payload.entries.indices.first(where: {
                        let candidate = payload.entries[$0]
                        return ["installed", "failed", "cancelled", "abandoned"].contains(candidate.state)
                            && candidate.remoteStagingPath == nil
                    })
                else { throw JournalError.oversized }
                payload.entries.remove(at: removableIndex)
            }
            payload.entries.append(entry)
        }
        try writePayload(payload)
    }

    public func clear(operationID: UUID) throws {
        var payload = try readPayload()
        payload.entries.removeAll { $0.operationID == operationID }
        if payload.entries.isEmpty {
            if fileManager.fileExists(atPath: fileURL.path) {
                try fileManager.removeItem(at: fileURL)
            }
        } else {
            try writePayload(payload)
        }
    }

    private func readPayload() throws -> Payload {
        let directory = fileURL.deletingLastPathComponent()
        guard fileManager.fileExists(atPath: directory.path) else {
            return Payload(version: 1, entries: [])
        }
        let directoryValues = try directory.resourceValues(forKeys: [
            .isDirectoryKey, .isSymbolicLinkKey,
        ])
        guard directoryValues.isDirectory == true, directoryValues.isSymbolicLink != true else {
            throw JournalError.invalidEntry
        }
        guard fileManager.fileExists(atPath: fileURL.path) else {
            return Payload(version: 1, entries: [])
        }
        let values = try fileURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw JournalError.invalidEntry
        }
        let data = try Data(contentsOf: fileURL)
        guard !data.isEmpty, data.count <= 65_536 else { throw JournalError.oversized }
        let decoder = JSONDecoder()
        let payload: Payload
        if let decoded = try? decoder.decode(Payload.self, from: data) {
            payload = decoded
        } else {
            // Version-1 single-entry journal migration.
            let legacy = try decoder.decode(Entry.self, from: data)
            payload = Payload(version: 1, entries: [legacy])
        }
        guard payload.version == 1, payload.entries.count <= 16 else {
            throw JournalError.invalidEntry
        }
        for entry in payload.entries { try Self.validate(entry) }
        guard
            Set(payload.entries.map { $0.deviceUDID.lowercased() }).count
                == payload.entries.count,
            Set(payload.entries.map(\.operationID)).count == payload.entries.count
        else { throw JournalError.invalidEntry }
        return payload
    }

    private func writePayload(_ payload: Payload) throws {
        let directory = fileURL.deletingLastPathComponent()
        try fileManager.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: Self.fileProtectionAttributes)
        let directoryValues = try directory.resourceValues(forKeys: [
            .isDirectoryKey, .isSymbolicLinkKey,
        ])
        guard directoryValues.isDirectory == true, directoryValues.isSymbolicLink != true else {
            throw JournalError.invalidEntry
        }
        let data = try JSONEncoder().encode(payload)
        guard data.count <= 65_536 else { throw JournalError.oversized }
        try data.write(to: fileURL, options: Self.writeOptions)
        #if os(iOS) || os(tvOS) || os(watchOS)
            try fileManager.setAttributes(
                Self.fileProtectionAttributes,
                ofItemAtPath: fileURL.path)
        #endif
    }

    private static func isSafeBundleIdentifier(_ value: String) -> Bool {
        value.utf8.count >= 3 && value.utf8.count <= 255
            && value.contains(".")
            && !value.unicodeScalars.contains(where: {
                CharacterSet.controlCharacters.contains($0)
                    || CharacterSet.whitespacesAndNewlines.contains($0)
            })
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
            ["installing", "cancelling", "installed", "failed", "cancelled", "interrupted", "abandoned"].contains(entry.state),
            entry.bundleIdentifier.map(Self.isSafeBundleIdentifier) ?? true,
            entry.remoteStagingPath.map(Self.isSafeRemoteStagingPath) ?? true
        else { throw JournalError.invalidEntry }
    }
}
