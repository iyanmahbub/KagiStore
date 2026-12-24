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
        ]
        let bytes = try PropertyListSerialization.data(
            fromPropertyList: plist, format: .xml, options: 0)

        let record = try PairingRecord.importPlist(bytes, origin: "pairing.plist")
        XCTAssertEqual(record.format, .remotePairing)
        XCTAssertEqual(record.deviceUDID, "DEVICE-UDID")
        XCTAssertEqual(record.deviceName, "Test iPhone")
        XCTAssertEqual(record.identityKind, .deviceIdentifier)
        let exported = try PropertyListSerialization.propertyList(
            from: record.exportPlist(), options: [], format: nil) as? [String: Any]
        XCTAssertEqual(exported?["private_key"] as? Data, privateKey.rawRepresentation)
    }

    func testHostIdentifierIsNotMisrepresentedAsDeviceUDID() throws {
        let privateKey = Curve25519.Signing.PrivateKey()
        let plist: [String: Any] = [
            "public_key": privateKey.publicKey.rawRepresentation,
            "private_key": privateKey.rawRepresentation,
            "identifier": "HOST-IDENTITY-1234",
        ]
        let bytes = try PropertyListSerialization.data(
            fromPropertyList: plist, format: .binary, options: 0)

        let record = try PairingRecord.importPlist(bytes)
        XCTAssertEqual(record.deviceUDID, "HOST-IDENTITY-1234")
        XCTAssertEqual(record.identityKind, .remotePairingHostIdentifier)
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
}
