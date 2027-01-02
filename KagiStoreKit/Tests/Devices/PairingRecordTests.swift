//
//  PairingRecordTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import CryptoKit
import Foundation
import XCTest
@testable import KagiStoreKit

final class PairingRecordTests: XCTestCase {
    func testImportsStructurallyCompleteLockdownRecord() throws {
        let plist: [String: Any] = [
            "DeviceID": "DEVICE-UDID",
            "DeviceName": "Test iPhone",
            "HostID": "HOST-ID",
            "SystemBUID": "SYSTEM-BUID",
            "DeviceCertificate": Data([1]),
            "HostCertificate": Data([2]),
            "HostPrivateKey": Data([3]),
            "RootCertificate": Data([4]),
            "RootPrivateKey": Data([5]),
        ]
        let bytes = try PropertyListSerialization.data(
            fromPropertyList: plist, format: .xml, options: 0)

        let record = try PairingRecord.importPlist(bytes)
        XCTAssertEqual(record.format, .lockdown)
        XCTAssertEqual(record.deviceUDID, "DEVICE-UDID")
        XCTAssertEqual(record.identityKind, .deviceIdentifier)
    }

    func testRejectsIncompleteLockdownCredential() throws {
        let plist: [String: Any] = ["DeviceID": "DEVICE-UDID", "HostID": "HOST-ID"]
        let bytes = try PropertyListSerialization.data(
            fromPropertyList: plist, format: .xml, options: 0)
        XCTAssertThrowsError(try PairingRecord.importPlist(bytes))
    }

    func testRejectsOversizedPairingPayloadBeforePlistParsing() {
        let oversized = Data(repeating: 0, count: PairingRecord.maximumImportSize + 1)
        XCTAssertThrowsError(try PairingRecord.importPlist(oversized)) { error in
            XCTAssertEqual(error as? PairingRecord.PairingError, .tooLarge)
        }
    }

    func testImportsSourceFormatRemotePairingCredentialAndPeerMetadata() throws {
        let privateKey = Curve25519.Signing.PrivateKey()
        let plist: [String: Any] = [
            "public_key": privateKey.publicKey.rawRepresentation,
            "private_key": privateKey.rawRepresentation,
            "identifier": "HOST-IDENTITY-1234",
            "alt_irk": Data(repeating: 0x42, count: 16),
            "peer_udid": "DEVICE-UDID",
            "peer_name": "Test iPhone",
            "peer_identifier": "PEER-ACCOUNT-ID",
            "peer_alt_irk": Data(repeating: 0x24, count: 16),
            "peer_public_key": Curve25519.Signing.PrivateKey().publicKey.rawRepresentation,
        ]
        let bytes = try PropertyListSerialization.data(
            fromPropertyList: plist, format: .xml, options: 0)

        let record = try PairingRecord.importPlist(bytes, origin: "pairing.plist")
        XCTAssertEqual(record.format, .remotePairing)
        XCTAssertEqual(record.deviceUDID, "DEVICE-UDID")
        XCTAssertEqual(record.deviceName, "Test iPhone")
        XCTAssertEqual(record.identityKind, .deviceIdentifier)
        XCTAssertEqual(record.remotePairingPeerIdentifier, "PEER-ACCOUNT-ID")
        XCTAssertEqual(record.remotePairingPeerAltIRK, Data(repeating: 0x24, count: 16))
        XCTAssertEqual(record.remotePairingPeerPublicKey?.count, 32)
        let exported =
            try PropertyListSerialization.propertyList(
                from: record.exportPlist(), options: [], format: nil) as? [String: Any]
        XCTAssertEqual(exported?["private_key"] as? Data, privateKey.rawRepresentation)
        XCTAssertNil(exported?["peer_udid"])
        XCTAssertNil(exported?["peer_name"])
        XCTAssertNil(exported?["peer_identifier"])
        XCTAssertNil(exported?["peer_alt_irk"])
        XCTAssertNil(exported?["peer_public_key"])
    }

    func testHostIdentifierIsNotMisrepresentedAsDeviceUDID() throws {
        let privateKey = Curve25519.Signing.PrivateKey()
        let plist: [String: Any] = [
            "public_key": privateKey.publicKey.rawRepresentation,
            "private_key": privateKey.rawRepresentation,
            "Identifier": "HOST-IDENTITY-1234",
        ]
        let bytes = try PropertyListSerialization.data(
            fromPropertyList: plist, format: .binary, options: 0)

        let record = try PairingRecord.importPlist(bytes)
        XCTAssertEqual(record.deviceUDID, "HOST-IDENTITY-1234")
        XCTAssertEqual(record.identityKind, .remotePairingHostIdentifier)
    }

    func testIdentityKeySeparatesFormatsKindsAndFullRemoteHostIdentity() throws {
        let firstKey = Curve25519.Signing.PrivateKey()
        let secondKey = Curve25519.Signing.PrivateKey()
        func remoteRecord(
            identifier: String, key: Curve25519.Signing.PrivateKey
        ) throws -> PairingRecord {
            let plist: [String: Any] = [
                "public_key": key.publicKey.rawRepresentation,
                "private_key": key.rawRepresentation,
                "identifier": identifier,
                "peer_udid": "DEVICE-UDID",
            ]
            let bytes = try PropertyListSerialization.data(
                fromPropertyList: plist, format: .binary, options: 0)
            return try PairingRecord.importPlist(bytes)
        }

        let first = try remoteRecord(identifier: "HOST-IDENTITY-A", key: firstKey)
        let same = try remoteRecord(identifier: "HOST-IDENTITY-A", key: firstKey)
        let second = try remoteRecord(identifier: "HOST-IDENTITY-B", key: secondKey)
        let hostOnly = PairingRecord(
            deviceUDID: "DEVICE-UDID", deviceName: "iPhone",
            identityKind: .remotePairingHostIdentifier,
            tag: first.tag, format: .remotePairing, payload: Data([1]))
        let delimiterOne = PairingRecord(
            deviceUDID: "A-B", deviceName: "One", tag: "C", payload: Data([1]))
        let delimiterTwo = PairingRecord(
            deviceUDID: "A", deviceName: "Two", tag: "B-C", payload: Data([1]))
        let otherFormat = PairingRecord(
            deviceUDID: "DEVICE-UDID", deviceName: "iPhone",
            identityKind: .deviceIdentifier, tag: first.tag,
            format: .lockdown, payload: Data([1]))

        XCTAssertEqual(first.id, same.id)
        XCTAssertNotEqual(first.id, second.id)
        var legacyObject = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(first)) as? [String: Any])
        legacyObject["tag"] = "HOST-IDE"
        let legacyBytes = try JSONSerialization.data(withJSONObject: legacyObject)
        let migratedLegacyRecord = try JSONDecoder().decode(PairingRecord.self, from: legacyBytes)
        XCTAssertEqual(migratedLegacyRecord.id, first.id)
        XCTAssertEqual(migratedLegacyRecord.tag, first.tag)
        XCTAssertNotEqual(first.id, hostOnly.id)
        XCTAssertNotEqual(first.id, otherFormat.id)
        XCTAssertNotEqual(delimiterOne.id, delimiterTwo.id)
        XCTAssertEqual(first.deviceUDID, second.deviceUDID)
        XCTAssertNotEqual(first.tag, second.tag)
    }

    func testRejectsConflictingOrMalformedPeerIdentityFields() throws {
        let key = Curve25519.Signing.PrivateKey()
        let base: [String: Any] = [
            "public_key": key.publicKey.rawRepresentation,
            "private_key": key.rawRepresentation,
            "identifier": "HOST-IDENTITY",
            "peer_udid": "DEVICE-A",
        ]
        var conflicting = base
        conflicting["DeviceID"] = "DEVICE-B"
        let conflictingBytes = try PropertyListSerialization.data(
            fromPropertyList: conflicting, format: .xml, options: 0)
        XCTAssertThrowsError(try PairingRecord.importPlist(conflictingBytes))

        var malformed = base
        malformed["peer_udid"] = ""
        let malformedBytes = try PropertyListSerialization.data(
            fromPropertyList: malformed, format: .xml, options: 0)
        XCTAssertThrowsError(try PairingRecord.importPlist(malformedBytes))
    }

    func testRejectsInconsistentOrMalformedRemotePairingKeys() throws {
        let privateKey = Curve25519.Signing.PrivateKey()
        let mismatched = Curve25519.Signing.PrivateKey()
        let plist: [String: Any] = [
            "public_key": mismatched.publicKey.rawRepresentation,
            "private_key": privateKey.rawRepresentation,
            "identifier": "HOST-IDENTITY",
        ]
        let bytes = try PropertyListSerialization.data(
            fromPropertyList: plist, format: .xml, options: 0)
        XCTAssertThrowsError(try PairingRecord.importPlist(bytes))

        var shortKey = plist
        shortKey["private_key"] = Data(repeating: 1, count: 31)
        let shortBytes = try PropertyListSerialization.data(
            fromPropertyList: shortKey, format: .xml, options: 0)
        XCTAssertThrowsError(try PairingRecord.importPlist(shortBytes))
    }

    func testPairingDisplayMetadataCannotEscapeExportFilename() {
        let record = PairingRecord(
            deviceUDID: "DEVICE/1", deviceName: "../Phone\\n",
            tag: "../../tag", payload: Data([1]))
        XCTAssertFalse(record.deviceName.contains("/"))
        XCTAssertFalse(record.exportFileName.contains("/"))
        XCTAssertFalse(record.exportFileName.contains("\\n"))
    }

    func testLegacyStoredRecordDecodesWithoutIdentityKind() throws {
        let record = PairingRecord(
            deviceUDID: "DEVICE-1", deviceName: "Phone", payload: Data([1, 2, 3]))
        let encoded = try JSONEncoder().encode(record)
        var value = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        value.removeValue(forKey: "identityKind")
        let legacyData = try JSONSerialization.data(withJSONObject: value)

        let restored = try JSONDecoder().decode(PairingRecord.self, from: legacyData)
        XCTAssertEqual(restored.identityKind, .deviceIdentifier)
        XCTAssertEqual(restored.payload, Data([1, 2, 3]))
    }

    func testRejectsMalformedRetainedPeerPublicKey() throws {
        let host = Curve25519.Signing.PrivateKey()
        for invalid in [
            Data(repeating: 0x01, count: 31),
            Data(repeating: 0x02, count: 33),
        ] {
            let plist: [String: Any] = [
                "identifier": "HOST-IDENTITY",
                "public_key": host.publicKey.rawRepresentation,
                "private_key": host.rawRepresentation,
                "peer_udid": "DEVICE-UDID",
                "peer_public_key": invalid,
            ]
            let bytes = try PropertyListSerialization.data(
                fromPropertyList: plist, format: .binary, options: 0)
            XCTAssertThrowsError(try PairingRecord.importPlist(bytes))
        }
    }
}
