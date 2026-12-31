//
//  RemotePairingInstallRecoveryJournalTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
@testable import KagiStoreKit

final class RemotePairingInstallRecoveryJournalTests: XCTestCase {
    func testJournalRoundTripsBoundedInstallStateAndClearsOnlyMatchingOperation() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let journal = RemotePairingInstallRecoveryJournal(
            fileURL: directory.appendingPathComponent("install-recovery.json"))
        let operationID = UUID()
        let fileName = UUID().uuidString + ".ipa"
        let entry = RemotePairingInstallRecoveryJournal.Entry(
            operationID: operationID,
            deviceUDID: "device-123",
            stagedFileName: fileName,
            artifactSHA256: String(repeating: "a", count: 64),
            progressFraction: 0.45,
            progressStage: "Uploading package",
            bundleIdentifier: "com.example.recoveredapp",
            remoteStagingPath: "/PublicStaging/KagiStore-\(UUID().uuidString).ipa"
        )

        let otherEntry = RemotePairingInstallRecoveryJournal.Entry(
            operationID: UUID(),
            deviceUDID: "device-456",
            stagedFileName: UUID().uuidString + ".ipa",
            artifactSHA256: String(repeating: "c", count: 64),
            startedAt: Date(timeIntervalSince1970: 2),
            state: "installed"
        )

        try journal.save(entry)
        try journal.save(otherEntry)
        XCTAssertEqual(try journal.load(deviceUDID: "device-123"), entry)
        XCTAssertEqual(try journal.load(deviceUDID: "device-456"), otherEntry)
        XCTAssertEqual(
            try journal.load(deviceUDID: "device-123")?.remoteStagingPath,
            entry.remoteStagingPath)

        try journal.clear(operationID: UUID())
        XCTAssertEqual(try journal.load(deviceUDID: "device-123"), entry)

        try journal.clear(operationID: operationID)
        XCTAssertNil(try journal.load(deviceUDID: "device-123"))
        XCTAssertEqual(try journal.load(deviceUDID: "device-456"), otherEntry)

        try journal.clear(operationID: otherEntry.operationID)
        XCTAssertNil(try journal.load())
    }

    func testLegacySingleEntryJournalMigratesWhenAnotherDeviceIsSaved() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = directory.appendingPathComponent("install-recovery.json")
        let journal = RemotePairingInstallRecoveryJournal(fileURL: fileURL)
        let legacy = RemotePairingInstallRecoveryJournal.Entry(
            operationID: UUID(),
            deviceUDID: "legacy-device",
            stagedFileName: UUID().uuidString + ".ipa",
            artifactSHA256: String(repeating: "d", count: 64),
            state: "interrupted"
        )
        try JSONEncoder().encode(legacy).write(to: fileURL)
        XCTAssertEqual(try journal.load(deviceUDID: "legacy-device"), legacy)

        let second = RemotePairingInstallRecoveryJournal.Entry(
            operationID: UUID(),
            deviceUDID: "second-device",
            stagedFileName: UUID().uuidString + ".ipa",
            artifactSHA256: String(repeating: "e", count: 64)
        )
        try journal.save(second)
        XCTAssertEqual(try journal.load(deviceUDID: "legacy-device"), legacy)
        XCTAssertEqual(try journal.load(deviceUDID: "second-device"), second)
    }

    func testJournalRejectsUnsafeTransferNameAndMalformedDigest() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let journal = RemotePairingInstallRecoveryJournal(
            fileURL: directory.appendingPathComponent("install-recovery.json"))
        let operationID = UUID()

        let unsafeName = RemotePairingInstallRecoveryJournal.Entry(
            operationID: operationID,
            deviceUDID: "device-123",
            stagedFileName: "../payload.ipa",
            artifactSHA256: String(repeating: "a", count: 64)
        )
        XCTAssertThrowsError(try journal.save(unsafeName))

        let unsafeRemotePath = RemotePairingInstallRecoveryJournal.Entry(
            operationID: operationID,
            deviceUDID: "device-123",
            stagedFileName: UUID().uuidString + ".ipa",
            artifactSHA256: String(repeating: "a", count: 64),
            remoteStagingPath: "/PublicStaging/../private.ipa"
        )
        XCTAssertThrowsError(try journal.save(unsafeRemotePath))

        let invalidBundleIdentifier = RemotePairingInstallRecoveryJournal.Entry(
            operationID: operationID,
            deviceUDID: "device-123",
            stagedFileName: UUID().uuidString + ".ipa",
            artifactSHA256: String(repeating: "a", count: 64),
            bundleIdentifier: "not a bundle id"
        )
        XCTAssertThrowsError(try journal.save(invalidBundleIdentifier))

        let invalidDigest = RemotePairingInstallRecoveryJournal.Entry(
            operationID: operationID,
            deviceUDID: "device-123",
            stagedFileName: UUID().uuidString + ".ipa",
            artifactSHA256: "not-a-digest"
        )
        XCTAssertThrowsError(try journal.save(invalidDigest))
    }

    func testInterruptedInstallRetainsRemoteStagingPathForManualReconciliation() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let journal = RemotePairingInstallRecoveryJournal(
            fileURL: directory.appendingPathComponent("install-recovery.json"))
        let remotePath = "/PublicStaging/KagiStore-\\(UUID().uuidString).ipa"
        let entry = RemotePairingInstallRecoveryJournal.Entry(
            operationID: UUID(),
            deviceUDID: "device-interrupted",
            stagedFileName: UUID().uuidString + ".ipa",
            artifactSHA256: String(repeating: "f", count: 64),
            state: "interrupted",
            message: "Device-side completion was not confirmed.",
            remoteStagingPath: remotePath
        )

        try journal.save(entry)
        let recovered = try XCTUnwrap(journal.load(deviceUDID: "device-interrupted"))
        XCTAssertEqual(recovered.state, "interrupted")
        XCTAssertEqual(recovered.remoteStagingPath, remotePath)
        XCTAssertEqual(recovered.operationID, entry.operationID)
    }

    func testProtectedStagedFileNamesRetainActiveAndInterruptedTransfersOnly() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let journal = RemotePairingInstallRecoveryJournal(
            fileURL: directory.appendingPathComponent("install-recovery.json"))
        let installingName = UUID().uuidString + ".ipa"
        let interruptedName = UUID().uuidString + ".ipa"
        let terminalName = UUID().uuidString + ".ipa"
        let abandonedName = UUID().uuidString + ".ipa"

        try journal.save(
            RemotePairingInstallRecoveryJournal.Entry(
                operationID: UUID(), deviceUDID: "active-device",
                stagedFileName: installingName,
                artifactSHA256: String(repeating: "a", count: 64),
                state: "installing"))
        try journal.save(
            RemotePairingInstallRecoveryJournal.Entry(
                operationID: UUID(), deviceUDID: "interrupted-device",
                stagedFileName: interruptedName,
                artifactSHA256: String(repeating: "b", count: 64),
                state: "interrupted"))
        try journal.save(
            RemotePairingInstallRecoveryJournal.Entry(
                operationID: UUID(), deviceUDID: "finished-device",
                stagedFileName: terminalName,
                artifactSHA256: String(repeating: "c", count: 64),
                state: "installed"))
        try journal.save(
            RemotePairingInstallRecoveryJournal.Entry(
                operationID: UUID(), deviceUDID: "abandoned-device",
                stagedFileName: abandonedName,
                artifactSHA256: String(repeating: "d", count: 64),
                state: "abandoned"))

        let protected = try journal.protectedStagedFileNames()
        XCTAssertEqual(protected, Set([installingName, interruptedName]))
        XCTAssertFalse(protected.contains(terminalName))
        XCTAssertFalse(protected.contains(abandonedName))
    }

    func testJournalRejectsMalformedAndOversizedPayloads() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = directory.appendingPathComponent("install-recovery.json")
        let journal = RemotePairingInstallRecoveryJournal(fileURL: fileURL)

        try Data("{".utf8).write(to: fileURL)
        XCTAssertThrowsError(try journal.load())

        try Data(repeating: 0x41, count: 65_537).write(to: fileURL)
        XCTAssertThrowsError(try journal.load())
    }

    func testRemoteStagingPathValidatorAllowsOnlyKagiStoreUUIDFiles() {
        XCTAssertTrue(
            RemotePairingInstallRecoveryJournal.isSafeRemoteStagingPath(
                "/PublicStaging/KagiStore-\(UUID().uuidString).ipa"))
        XCTAssertFalse(
            RemotePairingInstallRecoveryJournal.isSafeRemoteStagingPath(
                "/PublicStaging/OtherApp.ipa"))
        XCTAssertFalse(
            RemotePairingInstallRecoveryJournal.isSafeRemoteStagingPath(
                "/PublicStaging/KagiStore-../../other.ipa"))
    }

    func testJournalRejectsOutOfRangeProgressAndUnknownState() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let journal = RemotePairingInstallRecoveryJournal(
            fileURL: directory.appendingPathComponent("install-recovery.json"))
        let entry = RemotePairingInstallRecoveryJournal.Entry(
            operationID: UUID(),
            deviceUDID: "device-123",
            stagedFileName: UUID().uuidString + ".ipa",
            artifactSHA256: String(repeating: "b", count: 64),
            state: "surprise",
            progressFraction: 0.5
        )
        XCTAssertThrowsError(try journal.save(entry))
    }
}
