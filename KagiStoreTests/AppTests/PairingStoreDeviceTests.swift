//
//  PairingStoreDeviceTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
import KagiStoreKit
@testable import KagiStore

/// The pairing store and the device registry are two views of one fact: which
/// credentials exist. These tests exercise the seam between them through the real
/// import and delete paths, not by poking the registry directly.
@MainActor
final class PairingStoreDeviceTests: XCTestCase {

    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("device-store-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    /// A plist shaped like a classic lockdown pairing record.
    private func recordFile(udid: String, name: String) throws -> URL {
        let plist: [String: Any] = [
            "DeviceID": udid,
            "DeviceName": name,
            "HostID": "HOST-\(udid)",
            "SystemBUID": "SYSTEM-\(udid)",
            "DeviceCertificate": Data(repeating: 0x01, count: 32),
            "HostCertificate": Data(repeating: 0x02, count: 32),
            "HostPrivateKey": Data(repeating: 0x03, count: 32),
            "RootCertificate": Data(repeating: 0x04, count: 32),
            "RootPrivateKey": Data(repeating: 0x05, count: 32),
        ]
        let data = try PropertyListSerialization.data(
            fromPropertyList: plist, format: .xml, options: 0)
        let url = directory.appendingPathComponent("\(udid).plist")
        try data.write(to: url)
        return url
    }

    private func makeStore(vault: InMemoryCredentialVault = InMemoryCredentialVault()) -> PairingStore {
        PairingStore(
            fileURL: directory.appendingPathComponent("pairing.json"),
            vault: vault)
    }

    func testSelfPairingHostIdentitySurvivesPairingStoreRecreation() throws {
        let vault = InMemoryCredentialVault()
        let firstStore = makeStore(vault: vault)
        let first = try firstStore.loadOrCreateSelfPairingHostIdentity(
            name: "KagiStore",
            model: "iPhone16,2")

        let relaunchedStore = makeStore(vault: vault)
        let restored = try relaunchedStore.loadOrCreateSelfPairingHostIdentity(
            name: "KagiStore",
            model: "iPhone16,2")

        XCTAssertEqual(restored.identifier, first.identifier)
        XCTAssertEqual(restored.altIRK, first.altIRK)
        XCTAssertEqual(restored.pairableHostAuthTag, first.pairableHostAuthTag)
        XCTAssertEqual(try restored.makeSigningKey().rawRepresentation, first.privateKeyData)
    }

    func testImportingARecordAddsTheDeviceItBelongsTo() throws {
        let store = makeStore()
        try store.importFrom(recordFile(udid: "DEVICE-ONE", name: "Yan's iPhone"))

        XCTAssertEqual(store.records.count, 1)
        XCTAssertEqual(store.deviceRegistry.devices.count, 1)
        let device = try XCTUnwrap(store.deviceRegistry.devices.first)
        XCTAssertEqual(device.name, "Yan's iPhone")
        XCTAssertEqual(device.identifier, "DEVICE-ONE")
        XCTAssertEqual(device.transport, .lockdown)
        XCTAssertEqual(device.credentialState, .credentialHeld)
        XCTAssertFalse(device.hasEverConnected)
        XCTAssertEqual(store.deviceRegistry.activeID, device.id)
    }

    func testDeletingTheLastCredentialKeepsTheDeviceAndSaysWhy() throws {
        let store = makeStore()
        try store.importFrom(recordFile(udid: "DEVICE-ONE", name: "Yan's iPhone"))
        let recordID = try XCTUnwrap(store.records.first).id

        store.remove(id: recordID)

        XCTAssertTrue(store.records.isEmpty)
        let device = try XCTUnwrap(store.deviceRegistry.devices.first)
        XCTAssertEqual(device.credentialState, .credentialMissing)
        XCTAssertFalse(store.deviceRegistry.connectable.contains { $0.id == device.id })
        XCTAssertTrue(store.deviceNotice?.contains("Yan's iPhone") == true)
    }

    func testReimportingTheSameCredentialAddsNoSecondDevice() throws {
        let store = makeStore()
        let file = try recordFile(udid: "DEVICE-ONE", name: "Yan's iPhone")
        try store.importFrom(file)
        try store.importFrom(file)

        XCTAssertEqual(store.records.count, 1)
        XCTAssertEqual(store.deviceRegistry.devices.count, 1)
        XCTAssertTrue(store.errorMessage?.contains("already stored") == true)
    }

    func testTwoDevicesStaySeparateAndSelectionMovesTheTarget() throws {
        let store = makeStore()
        try store.importFrom(recordFile(udid: "DEVICE-ONE", name: "One"))
        try store.importFrom(recordFile(udid: "DEVICE-TWO", name: "Two"))
        XCTAssertEqual(store.deviceRegistry.devices.count, 2)

        let second = try XCTUnwrap(store.deviceRegistry.devices.first { $0.identifier == "DEVICE-TWO" })
        XCTAssertTrue(store.selectDevice(id: second.id))
        XCTAssertEqual(store.deviceRegistry.activeID, second.id)

        // Selecting a device that is not known must not invent one.
        XCTAssertFalse(store.selectDevice(id: "lockdown:NOT-A-DEVICE"))
        XCTAssertEqual(store.deviceRegistry.devices.count, 2)
    }

    func testAHeldCredentialNeverReadsAsAConnection() throws {
        let store = makeStore()
        try store.importFrom(recordFile(udid: "DEVICE-ONE", name: "One"))
        let device = try XCTUnwrap(store.deviceRegistry.devices.first)

        XCTAssertTrue(store.deviceRegistry.connectable.contains { $0.id == device.id })
        XCTAssertTrue(device.capabilities.isUnobserved)
        XCTAssertNil(device.lastSuccessfulConnection)
    }

    // MARK: - Key-set audit at import

    /// The same record with one key written twice. A reader keeps one of them
    /// silently; the file still parses, which is why this must be noticed from the
    /// text and not from the parsed dictionary.
    private func duplicatedKeyFile(udid: String) throws -> URL {
        let plist: [String: Any] = [
            "DeviceID": udid,
            "DeviceName": "Duplicate",
            "HostID": "HOST-A",
            "SystemBUID": "SYSTEM-A",
            "DeviceCertificate": Data(repeating: 0x01, count: 32),
            "HostCertificate": Data(repeating: 0x02, count: 32),
            "HostPrivateKey": Data(repeating: 0x03, count: 32),
            "RootCertificate": Data(repeating: 0x04, count: 32),
            "RootPrivateKey": Data(repeating: 0x05, count: 32),
        ]
        let data = try PropertyListSerialization.data(
            fromPropertyList: plist, format: .xml, options: 0)
        guard var text = String(data: data, encoding: .utf8),
            let closing = text.range(of: "</dict>", options: .backwards)
        else {
            throw XCTSkip("the fixture could not be built as XML")
        }
        text.insert(contentsOf: "<key>HostID</key><string>HOST-B</string>", at: closing.lowerBound)
        let url = directory.appendingPathComponent("\(udid).plist")
        try Data(text.utf8).write(to: url)
        return url
    }

    func testARecordWithADuplicatedKeyIsKeptButFlagged() throws {
        let store = makeStore()
        try store.importFrom(duplicatedKeyFile(udid: "DEVICE-DUP"))

        XCTAssertEqual(store.records.count, 1, "an imported record is never silently dropped")
        XCTAssertEqual(store.deviceRegistry.devices.count, 1, "the device is still known")
        let flagged = try XCTUnwrap(store.recordsNeedingAttention.first)
        XCTAssertEqual(flagged.record.deviceUDID, "DEVICE-DUP")
        XCTAssertTrue(flagged.issues.contains(.duplicateKey("HostID")))
        XCTAssertTrue(store.isUnusable(flagged.record))
    }

    func testACleanRecordIsNotFlagged() throws {
        let store = makeStore()
        try store.importFrom(recordFile(udid: "DEVICE-CLEAN", name: "Clean"))

        XCTAssertTrue(store.recordsNeedingAttention.isEmpty)
        let record = try XCTUnwrap(store.records.first)
        XCTAssertFalse(store.isUnusable(record))
    }

    func testDeletingARecordForgetsWhatTheAuditSaid() throws {
        let store = makeStore()
        try store.importFrom(duplicatedKeyFile(udid: "DEVICE-DUP"))
        let recordID = try XCTUnwrap(store.records.first).id

        store.remove(id: recordID)

        XCTAssertTrue(store.recordsNeedingAttention.isEmpty)
        XCTAssertTrue(store.recordAudits.isEmpty)
    }

    func testARestoredRecordIsUnknownRatherThanUnusable() async throws {
        let vault = InMemoryCredentialVault()
        let first = makeStore(vault: vault)
        try first.importFrom(recordFile(udid: "DEVICE-RESTORED", name: "Restored"))

        // A relaunch restores records from the Keychain. Audits are not persisted,
        // because the stored payload is a re-encoding and diagnosing a re-encoding
        // would be diagnosing the wrong bytes.
        let relaunched = makeStore(vault: vault)
        await relaunched.reload()

        XCTAssertEqual(relaunched.records.count, 1)
        XCTAssertTrue(relaunched.recordAudits.isEmpty)
        let record = try XCTUnwrap(relaunched.records.first)
        XCTAssertFalse(relaunched.isUnusable(record))
        XCTAssertTrue(relaunched.recordsNeedingAttention.isEmpty)
    }
}
