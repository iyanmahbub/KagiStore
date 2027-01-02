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
        XCTAssertTrue(
            identity.serialNumber.allSatisfy {
                "0123456789ABCDEF".contains($0)
            })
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

    func testNewPairSetupIdentityRotatesSigningKeyAndIdentifierWithRetainedIRK() throws {
        let retainedIRK = Data(repeating: 0x6B, count: 16)
        let first = try RemotePairingPairSetupHostIdentity(
            name: "KagiStore",
            model: "iPhone17,1",
            altIRK: retainedIRK)
        let second = try RemotePairingPairSetupHostIdentity(
            name: "KagiStore",
            model: "iPhone17,1",
            altIRK: retainedIRK)

        XCTAssertEqual(first.altIRK, retainedIRK)
        XCTAssertEqual(second.altIRK, retainedIRK)
        XCTAssertNotEqual(first.identifier, second.identifier)
        XCTAssertNotEqual(first.privateKeyData, second.privateKeyData)
        XCTAssertNotEqual(first.pairableHostAuthTag, second.pairableHostAuthTag)
    }

    func testFreshIdentityRejectsMalformedRetainedIRK() {
        XCTAssertThrowsError(
            try RemotePairingPairSetupHostIdentity(
                name: "KagiStore",
                model: "iPhone17,1",
                altIRK: Data(repeating: 0x01, count: 15)
            )
        )
    }
}
