//
//  LoopbackTunnelTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

final class LoopbackTunnelTests: XCTestCase {
    func testObservedLoopbackRouteIsDiagnosticOnly() {
        XCTAssertTrue(LoopbackTunnel.Status.active.message.contains("identity is still unverified"))
        XCTAssertTrue(LoopbackTunnel.Status.inactive.message.contains("not active"))
        XCTAssertTrue(LoopbackTunnel.Status.unsupported.message.contains("unavailable"))
    }
}
