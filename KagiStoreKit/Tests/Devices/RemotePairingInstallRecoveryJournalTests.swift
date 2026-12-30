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
            remoteStagingPath: "/PublicStaging/KagiStore-\(UUID().uuidString).ipa"
        )

        try journal.save(entry)
        XCTAssertEqual(try journal.load(), entry)
        XCTAssertEqual(
            try journal.load()?.remoteStagingPath,
            entry.remoteStagingPath)

        try journal.clear(operationID: UUID())
        XCTAssertEqual(try journal.load(), entry)

        try journal.clear(operationID: operationID)
        XCTAssertNil(try journal.load())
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

        let invalidDigest = RemotePairingInstallRecoveryJournal.Entry(
            operationID: operationID,
            deviceUDID: "device-123",
            stagedFileName: UUID().uuidString + ".ipa",
            artifactSHA256: "not-a-digest"
        )
        XCTAssertThrowsError(try journal.save(invalidDigest))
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

        try Data(repeating: 0x41, count: 16_385).write(to: fileURL)
        XCTAssertThrowsError(try journal.load())
    }

    func testRemoteStagingPathValidatorAllowsOnlyKagiStoreUUIDFiles() {
        XCTAssertTrue(RemotePairingInstallRecoveryJournal.isSafeRemoteStagingPath(
            "/PublicStaging/KagiStore-\(UUID().uuidString).ipa"))
        XCTAssertFalse(RemotePairingInstallRecoveryJournal.isSafeRemoteStagingPath(
            "/PublicStaging/OtherApp.ipa"))
        XCTAssertFalse(RemotePairingInstallRecoveryJournal.isSafeRemoteStagingPath(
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
