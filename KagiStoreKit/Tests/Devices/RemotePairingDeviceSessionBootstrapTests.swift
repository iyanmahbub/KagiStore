//
//  RemotePairingDeviceSessionBootstrapTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import Network
import XCTest
@testable import KagiStoreKit

final class RemotePairingDeviceSessionBootstrapTests: XCTestCase {
    func testOuterCarrierIPv6AddressIsNormalizedWithoutScope() throws {
        let address = try XCTUnwrap(IPv6Address("fe80::1234"))
        let host = NWEndpoint.Host.ipv6(address)
        XCTAssertEqual(
            RemotePairingDeviceSessionBootstrap.outerCarrierIPv6Address(from: host),
            "fe80::1234")
    }

    func testIPv4OuterCarrierDoesNotAddIPv6Exclusion() throws {
        let address = try XCTUnwrap(IPv4Address("192.0.2.10"))
        let host = NWEndpoint.Host.ipv4(address)
        XCTAssertNil(
            RemotePairingDeviceSessionBootstrap.outerCarrierIPv6Address(from: host))
    }
}
