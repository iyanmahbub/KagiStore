//
//  DeviceRegistryTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// What the registry may and may not claim about a device.
///
/// The rules under test are the ones that keep a user from being told a device is
/// connected when nothing has connected: a credential is not a session, a failed
/// attempt changes nothing but its timestamp, and a capability exists only once
/// something observed it.
///
/// **These tests have not been executed.** There is no Swift toolchain in this
/// environment.
final class DeviceRegistryTests: XCTestCase {

    private func record(
        _ identifier: String = "00008110-000000000000001E",
        name: String = "Test iPhone",
        tag: String = "default",
        format: PairingRecord.Format = .lockdown,
        identityKind: PairingRecord.IdentityKind = .deviceIdentifier
    ) -> PairingRecord {
        PairingRecord(
            deviceUDID: identifier, deviceName: name, identityKind: identityKind,
            tag: tag, format: format, createdAt: Date(timeIntervalSince1970: 1_800_000_000),
            payload: Data("payload".utf8))
    }

    func testLearningARecordAddsTheDeviceAndSelectsIt() {
        var registry = DeviceRegistry()
        registry.learn(record: record())
        XCTAssertEqual(registry.devices.count, 1)
        XCTAssertEqual(registry.active?.identifier, "00008110-000000000000001E")
        XCTAssertEqual(registry.active?.credentialState, .credentialHeld)
    }

    func testTheSameRecordTwiceIsStillOneDeviceWithOneCredential() {
        var registry = DeviceRegistry()
        registry.learn(record: record())
        registry.learn(record: record())
        XCTAssertEqual(registry.devices.count, 1)
        XCTAssertEqual(registry.devices[0].pairingRecordIDs.count, 1)
    }

    func testASecondRecordForTheSameDeviceAddsACredentialNotADevice() {
        var registry = DeviceRegistry()
        registry.learn(record: record(tag: "default"))
        registry.learn(record: record(tag: "second-host"))
        XCTAssertEqual(registry.devices.count, 1)
        XCTAssertEqual(registry.devices[0].pairingRecordIDs.count, 2)
    }

    func testTheSameIdentifierUnderTwoTransportsStaysTwoDevices() {
        // One phone can be known through a lockdown record and through a
        // RemotePairing identity, and one must not overwrite the other.
        var registry = DeviceRegistry()
        registry.learn(record: record())
        registry.learn(record: record(format: .remotePairing, identityKind: .remotePairingHostIdentifier))
        XCTAssertEqual(registry.devices.count, 2)
        XCTAssertEqual(Set(registry.devices.map(\.transport)), [.lockdown, .remotePairing])
    }

    func testIdentifiersAreTrimmedSoWhitespaceCannotForkADevice() {
        var registry = DeviceRegistry()
        registry.learn(record: record("  DEVICE-1  "))
        registry.learn(record: record("DEVICE-1"))
        XCTAssertEqual(registry.devices.count, 1)
    }

    func testACapabilityIsNotInferredFromTheTransport() {
        var registry = DeviceRegistry()
        registry.learn(record: record())
        guard let device = registry.active else {
            return XCTFail("the learned device must be the active one")
        }
        XCTAssertEqual(device.capabilities.isUnobserved, true)
        XCTAssertEqual(device.hasEverConnected, false)
    }

    func testAFailedAttemptRecordsItsTimeAndChangesNothingElse() {
        var registry = DeviceRegistry()
        registry.learn(record: record())
        let id = registry.devices[0].id
        registry.record(
            attempt: id, at: Date(timeIntervalSince1970: 1_800_000_100), succeeded: true,
            observed: DeviceRegistry.Capabilities(installs: true))
        registry.record(
            attempt: id, at: Date(timeIntervalSince1970: 1_800_000_200), succeeded: false)
        XCTAssertEqual(registry.devices[0].capabilities.installs, true)
        XCTAssertEqual(
            registry.devices[0].lastAttempt,
            Date(timeIntervalSince1970: 1_800_000_200))
    }

    func testASuccessfulAttemptRecordsTheConnectionAndWhatItObserved() {
        var registry = DeviceRegistry()
        registry.learn(record: record())
        let id = registry.devices[0].id
        registry.record(
            attempt: id, at: Date(timeIntervalSince1970: 1_800_000_300), succeeded: true,
            observed: DeviceRegistry.Capabilities(installs: true, profileInstall: true))
        XCTAssertEqual(registry.devices[0].hasEverConnected, true)
        XCTAssertEqual(registry.devices[0].capabilities.fileTransfer, false)
        XCTAssertEqual(registry.devices[0].capabilities.profileInstall, true)
    }

    func testRecordingAgainstADeviceThatIsNotThereDoesNothing() {
        var registry = DeviceRegistry()
        registry.record(attempt: "lockdown:unknown", at: Date(), succeeded: true)
        XCTAssertTrue(registry.devices.isEmpty)
    }

    func testResettingHistoryKeepsTheDeviceButForgetsTheClaims() {
        var registry = DeviceRegistry()
        registry.learn(record: record())
        let id = registry.devices[0].id
        registry.record(
            attempt: id, at: Date(), succeeded: true,
            observed: DeviceRegistry.Capabilities(jit: true))
        registry.resetConnectionHistory(id: id)
        XCTAssertEqual(registry.devices.count, 1)
        XCTAssertEqual(registry.devices[0].hasEverConnected, false)
        XCTAssertTrue(registry.devices[0].capabilities.isUnobserved)
    }

    func testLosingEveryCredentialLeavesTheDeviceVisibleButUnusable() {
        var registry = DeviceRegistry()
        registry.learn(record: record())
        registry.forget(pairingRecordID: registry.devices[0].pairingRecordIDs[0])
        XCTAssertEqual(registry.devices.count, 1)
        XCTAssertEqual(registry.devices[0].credentialState, .credentialMissing)
        XCTAssertTrue(registry.connectable.isEmpty)
    }

    func testLosingOneOfTwoCredentialsKeepsTheDeviceUsable() {
        var registry = DeviceRegistry()
        registry.learn(record: record(tag: "a"))
        registry.learn(record: record(tag: "b"))
        registry.forget(pairingRecordID: registry.devices[0].pairingRecordIDs[0])
        XCTAssertEqual(registry.devices[0].credentialState, .credentialHeld)
        XCTAssertEqual(registry.connectable.count, 1)
    }

    func testReLearningAForgettenCredentialRestoresIt() {
        var registry = DeviceRegistry()
        registry.learn(record: record())
        registry.forget(pairingRecordID: registry.devices[0].pairingRecordIDs[0])
        registry.learn(record: record())
        XCTAssertEqual(registry.devices[0].credentialState, .credentialHeld)
    }

    func testSelectingAnUnknownDeviceIsRefused() {
        var registry = DeviceRegistry()
        registry.learn(record: record())
        XCTAssertFalse(registry.select(id: "lockdown:nope"))
        XCTAssertEqual(registry.active?.identifier, "00008110-000000000000001E")
    }

    func testRemovingTheActiveDeviceMovesSelectionToAnother() {
        var registry = DeviceRegistry()
        registry.learn(record: record("DEVICE-1"))
        registry.learn(record: record("DEVICE-2"))
        let first = registry.devices[0].id
        registry.select(id: first)
        registry.remove(id: first)
        XCTAssertEqual(registry.devices.count, 1)
        XCTAssertEqual(registry.active?.identifier, "DEVICE-2")
    }

    func testConnectableIsSortedByName() {
        var registry = DeviceRegistry()
        registry.learn(record: record("DEVICE-1", name: "Zed"))
        registry.learn(record: record("DEVICE-2", name: "Alpha"))
        XCTAssertEqual(registry.connectable.map(\.name), ["Alpha", "Zed"])
    }

    func testThereIsNoTrustedCredentialState() {
        // The registry may not cache trust: the device decides that per session.
        XCTAssertEqual(
            Set(DeviceRegistry.CredentialState.allCases.map(\.rawValue)),
            ["credentialHeld", "credentialMissing"])
    }

    func testTheRegistrySurvivesACodableRoundTrip() throws {
        var registry = DeviceRegistry()
        registry.learn(record: record())
        registry.record(
            attempt: registry.devices[0].id, at: Date(timeIntervalSince1970: 1_800_000_400),
            succeeded: true, observed: DeviceRegistry.Capabilities(installs: true))
        let data = try JSONEncoder().encode(registry)
        let restored = try JSONDecoder().decode(DeviceRegistry.self, from: data)
        XCTAssertEqual(restored, registry)
    }
}

extension DeviceRegistryTests {

    private func vault(_ records: [PairingRecord]) -> PairingVault {
        var vault = PairingVault()
        for record in records { vault.upsert(record) }
        return vault
    }

    func testSynchronisingLearnsARecordTheRegistryHasNeverSeen() {
        var registry = DeviceRegistry()
        let report = registry.synchronize(with: vault([record(tag: "a")]))
        XCTAssertEqual(registry.devices.count, 1)
        XCTAssertEqual(report.addedDevices.count, 1)
        XCTAssertEqual(registry.devices[0].credentialState, .credentialHeld)
    }

    func testSynchronisingAttachesANewCredentialToAKnownDevice() {
        var registry = DeviceRegistry()
        registry.learn(record: record(tag: "a"))
        let report = registry.synchronize(with: vault([record(tag: "a"), record(tag: "b")]))
        XCTAssertEqual(registry.devices.count, 1)
        XCTAssertEqual(report.addedCredentials, 1)
        XCTAssertEqual(report.addedDevices, [])
    }

    func testSynchronisingNoticesACredentialTheVaultNoLongerHas() {
        var registry = DeviceRegistry()
        registry.learn(record: record(tag: "a"))
        let report = registry.synchronize(with: vault([]))
        XCTAssertEqual(registry.devices.count, 1)
        XCTAssertEqual(registry.devices[0].credentialState, .credentialMissing)
        XCTAssertEqual(report.droppedCredentials.count, 1)
        XCTAssertEqual(report.devicesWithoutCredentials, [registry.devices[0].id])
    }

    func testSynchronisingTwiceOnUnchangedInputsReportsNothing() {
        var registry = DeviceRegistry()
        let current = vault([record(tag: "a")])
        registry.synchronize(with: current)
        let second = registry.synchronize(with: current)
        XCTAssertTrue(second.isEmpty)
    }

    func testARestoredCredentialBecomesHeldAgain() {
        var registry = DeviceRegistry()
        registry.synchronize(with: vault([]))
        registry.synchronize(with: vault([record(tag: "a")]))
        XCTAssertEqual(registry.devices[0].credentialState, .credentialHeld)
    }

    func testSynchronisingLeavesCapabilitiesAndHistoryAlone() {
        var registry = DeviceRegistry()
        registry.synchronize(with: vault([record(tag: "a")]))
        let id = registry.devices[0].id
        registry.record(
            attempt: id, at: Date(timeIntervalSince1970: 1_800_000_000),
            succeeded: true, observed: DeviceRegistry.Capabilities(installs: true))
        registry.synchronize(with: vault([record(tag: "a")]))
        XCTAssertEqual(registry.devices[0].capabilities.installs, true)
        XCTAssertEqual(registry.devices[0].hasEverConnected, true)
    }
}
