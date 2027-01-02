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
