//
//  PairingStoreRecoveryTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import CryptoKit
import XCTest
import KagiStoreKit
@testable import KagiStore

@MainActor
final class PairingStoreRecoveryTests: XCTestCase {
    func testCorruptKeychainPairingDataIsReportedWithoutBlockingRecovery() async throws {
        let vault = InMemoryCredentialVault()
        try vault.store(
            Data("not-json".utf8),
            forKey: CertificateVaultKeys.pairingRecords)
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "pairing-restore-\(UUID().uuidString)",
                isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PairingStore(
            fileURL: directory.appendingPathComponent("pairing.json"), vault: vault)

        await store.reload()

        XCTAssertTrue(store.records.isEmpty)
        XCTAssertTrue(store.errorMessage?.contains("unreadable") == true)
    }

    func testEmptyVaultLoadsAsFreshInstall() async {
        let store = PairingStore(vault: InMemoryCredentialVault())
        await store.reload()
        XCTAssertTrue(store.records.isEmpty)
        XCTAssertNil(store.errorMessage)
    }

    func testConflictingImportRequiresConfirmationAndPreservesOtherRecords() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("pairing-import-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PairingStore(
            fileURL: directory.appendingPathComponent("legacy.json"),
            vault: InMemoryCredentialVault())
        await store.reload()

        let original = try remotePairingData(identifier: "HOST-A", peer: "DEVICE-A")
        let replacement = try remotePairingData(identifier: "HOST-A", peer: "DEVICE-A")
        let unrelated = try remotePairingData(identifier: "HOST-B", peer: "DEVICE-B")
        let originalURL = try write(original, named: "original.plist", in: directory)
        let replacementURL = try write(replacement, named: "replacement.plist", in: directory)
        let unrelatedURL = try write(unrelated, named: "unrelated.plist", in: directory)

        store.importFrom(originalURL)
        let originalRecord = try XCTUnwrap(store.records.first)
        store.importFrom(originalURL)
        XCTAssertEqual(store.records.count, 1)
        XCTAssertNil(store.pendingReplacement)
        XCTAssertTrue(store.errorMessage?.contains("already stored") == true)
        store.importFrom(unrelatedURL)
        let unrelatedRecord = try XCTUnwrap(
            store.records.first(where: { $0.deviceUDID == "DEVICE-B" }))
        store.importFrom(replacementURL)

        XCTAssertEqual(store.records.count, 2)
        XCTAssertEqual(store.pendingReplacement?.id, originalRecord.id)
        XCTAssertEqual(
            store.records.first(where: { $0.id == originalRecord.id })?.payload,
            originalRecord.payload)

        store.cancelReplacement()
        XCTAssertNil(store.pendingReplacement)
        XCTAssertEqual(
            store.records.first(where: { $0.id == originalRecord.id })?.payload,
            originalRecord.payload)

        store.importFrom(replacementURL)
        store.confirmReplacement()
        XCTAssertNil(store.pendingReplacement)
        XCTAssertEqual(store.records.count, 2)
        XCTAssertNotEqual(
            store.records.first(where: { $0.id == originalRecord.id })?.payload,
            originalRecord.payload)
        XCTAssertEqual(
            store.records.first(where: { $0.id == unrelatedRecord.id })?.payload,
            unrelatedRecord.payload)

        store.remove(id: originalRecord.id)
        XCTAssertEqual(store.records.map { $0.id }, [unrelatedRecord.id])
        XCTAssertFalse((store.errorMessage ?? "").contains("private_key"))
    }

    func testRejectedCredentialErrorDoesNotEchoPrivateKeyMaterial() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("pairing-redaction-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PairingStore(
            fileURL: directory.appendingPathComponent("legacy.json"),
            vault: InMemoryCredentialVault())
        await store.reload()

        let secret = Curve25519.Signing.PrivateKey()
        let other = Curve25519.Signing.PrivateKey()
        let invalid = try PropertyListSerialization.data(
            fromPropertyList: [
                "public_key": other.publicKey.rawRepresentation,
                "private_key": secret.rawRepresentation,
                "identifier": "HOST-REDACT-TEST",
            ],
            format: .binary,
            options: 0)
        let url = try write(invalid, named: "invalid.plist", in: directory)

        store.importFrom(url)

        XCTAssertTrue(store.records.isEmpty)
        XCTAssertEqual(store.errorMessage, "The selected file is not a valid pairing record.")
        XCTAssertFalse(store.errorMessage?.contains(secret.rawRepresentation.base64EncodedString()) ?? true)
    }

    private func remotePairingData(identifier: String, peer: String) throws -> Data {
        let key = Curve25519.Signing.PrivateKey()
        return try PropertyListSerialization.data(
            fromPropertyList: [
                "public_key": key.publicKey.rawRepresentation,
                "private_key": key.rawRepresentation,
                "identifier": identifier,
                "peer_udid": peer,
            ],
            format: .binary,
            options: 0)
    }

    private func write(_ data: Data, named name: String, in directory: URL) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    func testEachNewSettingsPairSetupRotatesHostIdentityButRetainsInstallIRK() async throws {
        let vault = InMemoryCredentialVault()
        let store = PairingStore(vault: vault)
        await store.reload()

        let first = try await store.makeSelfPairingHostIdentity(
            name: "KagiStore",
            model: "iPhone17,1")
        let second = try await store.makeSelfPairingHostIdentity(
            name: "KagiStore",
            model: "iPhone17,1")

        func fields(_ identity: RemotePairingPairSetupHostIdentity) throws -> [String: Any] {
            let plist = try PropertyListSerialization.propertyList(
                from: identity.persistentRepresentation(),
                options: [],
                format: nil)
            return try XCTUnwrap(plist as? [String: Any])
        }
        let firstFields = try fields(first)
        let secondFields = try fields(second)

        XCTAssertNotEqual(first.identifier, second.identifier)
        XCTAssertNotEqual(firstFields["private_key"] as? Data, secondFields["private_key"] as? Data)
        XCTAssertEqual(first.altIRK, second.altIRK)
    }

    func testFreshPairSetupMigratesOnlyTheLegacyAdvertisementIRK() async throws {
        let vault = InMemoryCredentialVault()
        let legacy = try RemotePairingPairSetupHostIdentity(
            name: "KagiStore",
            model: "iPhone17,1")
        try vault.store(
            legacy.persistentRepresentation(),
            forKey: "pairing.self-host-identity.v1")
        let store = PairingStore(vault: vault)
        await store.reload()

        let fresh = try await store.makeSelfPairingHostIdentity(
            name: "KagiStore",
            model: "iPhone17,1")

        XCTAssertEqual(fresh.altIRK, legacy.altIRK)
        XCTAssertNotEqual(fresh.identifier, legacy.identifier)
        XCTAssertThrowsError(try vault.read(forKey: "pairing.self-host-identity.v1"))
        XCTAssertEqual(
            try vault.read(forKey: "pairing.self-host-alt-irk.v1"),
            legacy.altIRK)
    }
}
