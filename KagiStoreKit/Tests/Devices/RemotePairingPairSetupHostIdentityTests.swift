//
//  RemotePairingPairSetupHostIdentityTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2027 KagiStore. All rights reserved.
//
import Foundation
import XCTest
@testable import KagiStoreKit

final class RemotePairingPairSetupHostIdentityTests: XCTestCase {
    func testVirtualHostMetadataUsesLocallyAdministeredUnicastAddress() throws {
        let identity = try RemotePairingPairSetupHostIdentity(
            name: "KagiStore",
            model: "Mac17,7")

        XCTAssertEqual(identity.bluetoothAddress.count, 6)
        XCTAssertEqual(identity.bluetoothAddress[0] & 0x03, 0x02)
        XCTAssertEqual(identity.serialNumber.count, 12)
        XCTAssertTrue(identity.serialNumber.allSatisfy {
            "0123456789ABCDEF".contains($0)
        })
    }

    func testPersistentRepresentationRestoresTheSameLongLivedIdentity() throws {
        let original = try RemotePairingPairSetupHostIdentity(
            name: "KagiStore",
            model: "iPhone16,2")
        let encoded = try original.persistentRepresentation()
        let restored = try RemotePairingPairSetupHostIdentity(
            persistentRepresentation: encoded)

        XCTAssertEqual(restored.identifier, original.identifier)
        XCTAssertEqual(restored.name, original.name)
        XCTAssertEqual(restored.model, original.model)
        XCTAssertEqual(restored.altIRK, original.altIRK)
        XCTAssertEqual(restored.bluetoothAddress, original.bluetoothAddress)
        XCTAssertEqual(restored.serialNumber, original.serialNumber)
        XCTAssertEqual(try restored.makeSigningKey().rawRepresentation, original.privateKeyData)
        XCTAssertEqual(restored.pairableHostAuthTag, original.pairableHostAuthTag)
    }

    func testPersistentRepresentationRejectsTamperedPrivateIdentityMaterial() throws {
        let original = try RemotePairingPairSetupHostIdentity(
            name: "KagiStore",
            model: "iPhone16,2")
        let encoded = try original.persistentRepresentation()
        var root = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: encoded, options: [], format: nil)
                as? [String: Any])
        root["private_key"] = Data(repeating: 0, count: 31)
        let tampered = try PropertyListSerialization.data(
            fromPropertyList: root, format: .binary, options: 0)

        XCTAssertThrowsError(
            try RemotePairingPairSetupHostIdentity(persistentRepresentation: tampered))
    }

    func testSeparateHostIdentitiesDoNotReusePlaceholderMetadata() throws {
        let first = try RemotePairingPairSetupHostIdentity(
            name: "KagiStore",
            model: "Mac17,7")
        let second = try RemotePairingPairSetupHostIdentity(
            name: "KagiStore",
            model: "Mac17,7")

        XCTAssertNotEqual(first.bluetoothAddress, second.bluetoothAddress)
        XCTAssertNotEqual(first.serialNumber, second.serialNumber)
        XCTAssertNotEqual(first.altIRK, second.altIRK)
    }
}
