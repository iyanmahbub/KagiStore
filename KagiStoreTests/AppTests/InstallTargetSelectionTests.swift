//
//  InstallTargetSelectionTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import CryptoKit
import XCTest
import KagiStoreKit
@testable import KagiStore

/// The device selection has to reach the identifier every install path reads,
/// and it must do so without inventing trust or overriding a working selection.
@MainActor
final class InstallTargetSelectionTests: XCTestCase {
    private let firstUDID = "00008030-000A1B2C3D4E5F60"
    private let secondUDID = "00008110-000D1E2F3A4B5C61"

    private func imported(_ name: String, peer: String, in directory: URL) throws -> URL {
        let key = Curve25519.Signing.PrivateKey()
        let data = try PropertyListSerialization.data(
            fromPropertyList: [
                "public_key": key.publicKey.rawRepresentation,
                "private_key": key.rawRepresentation,
                "identifier": name,
                "peer_udid": peer,
            ],
            format: .binary,
            options: 0)
        let url = directory.appendingPathComponent("\(name).plist")
        try data.write(to: url)
        return url
    }

    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("install-target-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    // MARK: - Selection propagates

    func testImportedRecordBecomesTheInstallationTarget() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        var applied: [String?] = []
        let store = PairingStore(
            fileURL: directory.appendingPathComponent("pairing.json"),
            vault: InMemoryCredentialVault(),
            onSelectionChanged: { applied.append($0?.deviceUDID) })
        await store.reload()

        store.importFrom(try imported("Host", peer: firstUDID, in: directory))

        XCTAssertEqual(store.records.first?.deviceUDID, firstUDID)
        XCTAssertEqual(applied, [firstUDID])
    }

    func testSelectingAnotherRecordChangesTheTarget() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        var applied: [String?] = []
        let store = PairingStore(
            fileURL: directory.appendingPathComponent("pairing.json"),
            vault: InMemoryCredentialVault(),
            onSelectionChanged: { applied.append($0?.deviceUDID) })
        await store.reload()

        store.importFrom(try imported("HostA", peer: firstUDID, in: directory))
        store.importFrom(try imported("HostB", peer: secondUDID, in: directory))
        guard let second = store.records.first(where: { $0.deviceUDID == secondUDID }) else {
            return XCTFail("expected the second record to be stored")
        }
        store.setPreferred(second)

        XCTAssertEqual(store.records.first?.deviceUDID, secondUDID)
        XCTAssertEqual(applied.last, secondUDID)
    }

    func testRemovingTheSelectedRecordFallsBackToTheRemainingOne() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        var applied: [String?] = []
        let store = PairingStore(
            fileURL: directory.appendingPathComponent("pairing.json"),
            vault: InMemoryCredentialVault(),
            onSelectionChanged: { applied.append($0?.deviceUDID) })
        await store.reload()

        store.importFrom(try imported("HostA", peer: firstUDID, in: directory))
        store.importFrom(try imported("HostB", peer: secondUDID, in: directory))
        guard let second = store.records.first(where: { $0.deviceUDID == secondUDID }) else {
            return XCTFail("expected the second record to be stored")
        }
        store.setPreferred(second)
        store.remove(id: second.id)

        XCTAssertEqual(store.records.map(\.deviceUDID), [firstUDID])
        XCTAssertEqual(applied.last, firstUDID)
    }

    func testReloadDoesNotRewriteTheStoredTarget() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        var callCount = 0
        let store = PairingStore(
            fileURL: directory.appendingPathComponent("pairing.json"),
            vault: InMemoryCredentialVault(),
            onSelectionChanged: { _ in callCount += 1 })

        await store.reload()

        XCTAssertEqual(callCount, 0)
    }

    // MARK: - Resulting identifier

    func testSelectionWritesTheIdentifierInstallsRead() throws {
        let suite = "install-target-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        InstallTargetStorage.applyPreferredDevice(nil, defaults: defaults)
        XCTAssertNil(defaults.string(forKey: InstallTargetStorage.legacyDeviceUDIDKey))

        let record = PairingRecord(
            deviceUDID: firstUDID, deviceName: "Test iPhone",
            identityKind: .remotePairingHostIdentifier, format: .remotePairing,
            payload: Data([0x01]))
        InstallTargetStorage.applyPreferredDevice(record, defaults: defaults)

        XCTAssertEqual(
            defaults.string(forKey: InstallTargetStorage.legacyDeviceUDIDKey), firstUDID)
        XCTAssertEqual(InstallTargetStorage.storedDeviceUDID(defaults: defaults), firstUDID)
    }

    func testMalformedRecordIdentifierIsNotWritten() throws {
        let suite = "install-target-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("00008030-000A1B2C3D4E5F60", forKey: InstallTargetStorage.legacyDeviceUDIDKey)

        let malformed = PairingRecord(
            deviceUDID: "not a udid", deviceName: "Broken",
            identityKind: .remotePairingHostIdentifier, format: .remotePairing,
            payload: Data([0x01]))
        InstallTargetStorage.applyPreferredDevice(malformed, defaults: defaults)

        XCTAssertEqual(
            defaults.string(forKey: InstallTargetStorage.legacyDeviceUDIDKey),
            "00008030-000A1B2C3D4E5F60")
    }

    func testLegacyIdentifierStillResolvesWhenNoRecordExists() throws {
        let suite = "install-target-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("  \(firstUDID)  ", forKey: InstallTargetStorage.legacyDeviceUDIDKey)

        XCTAssertEqual(InstallTargetStorage.storedDeviceUDID(defaults: defaults), firstUDID)
    }

    func testMalformedStoredIdentifierReadsAsAbsent() throws {
        let suite = "install-target-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("garbage value", forKey: InstallTargetStorage.legacyDeviceUDIDKey)

        XCTAssertNil(InstallTargetStorage.storedDeviceUDID(defaults: defaults))
    }
}
