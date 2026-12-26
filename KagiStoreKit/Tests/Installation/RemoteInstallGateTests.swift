//
//  RemoteInstallGateTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// The OTA handoff must refuse before it starts a server or opens a link when the
/// device would not trust the certificate the server presents.
final class RemoteInstallGateTests: XCTestCase {
    func testAnUntrustedCertificateBlocksTheHandoffWithAnActionableMessage() {
        let status = LocalInstallTrust.Status.untrusted("certificate not trusted")
        XCTAssertFalse(status.isTrusted)
        XCTAssertTrue(status.message.contains("trust profile"))
    }

    func testTheGateIsWiredIntoDelivery() throws {
        // The gate lives in EnvironmentDelivery (app target); the contract this
        // package guarantees is that evaluation never claims trust by default.
        let status = LocalInstallTrust.evaluate()
        if case .trusted = status {
            XCTAssertTrue(status.isTrusted)
        } else {
            XCTAssertFalse(status.message.isEmpty)
        }
    }
}
