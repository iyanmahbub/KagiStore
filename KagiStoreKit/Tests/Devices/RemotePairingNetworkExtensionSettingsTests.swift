//
//  RemotePairingNetworkExtensionSettingsTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
#if canImport(NetworkExtension) && canImport(Darwin)
    import NetworkExtension
    @testable import KagiStoreKit

    final class RemotePairingNetworkExtensionSettingsTests: XCTestCase {
        func testBuildsNegotiatedIPv6TunnelAndExcludesCarrierPeer() throws {
            let info = RemotePairingCDTunnelInfo(
                clientAddress: "fd00::2",
                clientNetmask: "ffff:ffff:ffff:ffff::",
                clientMTU: 1_500,
                serverAddress: "fd00::1",
                serverRSDPort: 58_783
            )
            let settings = try RemotePairingNetworkExtensionSettings.make(from: info)
            XCTAssertEqual(settings.tunnelRemoteAddress, "fd00::1")
            XCTAssertEqual(settings.mtu?.intValue, 1_500)
            let ipv6 = try XCTUnwrap(settings.ipv6Settings)
            XCTAssertEqual(ipv6.addresses, ["fd00::2"])
            XCTAssertEqual(ipv6.networkMasks, ["ffff:ffff:ffff:ffff::"])
            XCTAssertEqual(ipv6.includedRoutes?.first?.destinationAddress, "::")
            XCTAssertEqual(ipv6.excludedRoutes?.first?.destinationAddress, "fd00::1")
        }

        func testExcludesBothTunnelPeerAndResolvedOuterCarrierAddresses() throws {
            let info = RemotePairingCDTunnelInfo(
                clientAddress: "fd00::2",
                clientNetmask: "ffff:ffff:ffff:ffff::",
                clientMTU: 1_500,
                serverAddress: "fd00::1",
                serverRSDPort: 58_783
            )
            let settings = try RemotePairingNetworkExtensionSettings.make(
                from: info,
                excludingIPv6Addresses: ["2001:db8::10", "fd00::1"])
            let routes = try XCTUnwrap(settings.ipv6Settings?.excludedRoutes)
            XCTAssertEqual(
                Set(routes.map(\.destinationAddress)),
                Set(["fd00::1", "2001:db8::10"]))
        }

        func testRejectsNonContiguousNegotiatedIPv6SubnetMask() throws {
            let info = RemotePairingCDTunnelInfo(
                clientAddress: "fd00::2",
                clientNetmask: "ffff:ffff:0:ffff::",
                clientMTU: 1_500,
                serverAddress: "fd00::1",
                serverRSDPort: 58_783
            )
            XCTAssertThrowsError(try RemotePairingNetworkExtensionSettings.make(from: info)) {
                XCTAssertEqual(
                    $0 as? RemotePairingNetworkExtensionSettings.SettingsError,
                    .invalidIPv6Address)
            }
        }

        func testRejectsInvalidOuterCarrierIPv6Address() throws {
            let info = RemotePairingCDTunnelInfo(
                clientAddress: "fd00::2",
                clientNetmask: "ffff:ffff:ffff:ffff::",
                clientMTU: 1_500,
                serverAddress: "fd00::1",
                serverRSDPort: 58_783
            )
            XCTAssertThrowsError(
                try RemotePairingNetworkExtensionSettings.make(
                    from: info, excludingIPv6Addresses: ["not-ipv6"])
            ) {
                XCTAssertEqual(
                    $0 as? RemotePairingNetworkExtensionSettings.SettingsError,
                    .invalidIPv6Address)
            }
        }

        func testRejectsInvalidIPv6NegotiatedAddress() throws {
            let info = RemotePairingCDTunnelInfo(
                clientAddress: "not-ipv6",
                clientNetmask: "ffff:ffff:ffff:ffff::",
                clientMTU: 1_500,
                serverAddress: "fd00::1",
                serverRSDPort: 58_783
            )
            XCTAssertThrowsError(try RemotePairingNetworkExtensionSettings.make(from: info)) {
                XCTAssertEqual(
                    $0 as? RemotePairingNetworkExtensionSettings.SettingsError,
                    .invalidIPv6Address
                )
            }
        }

        func testRejectsInvalidMTU() throws {
            let info = RemotePairingCDTunnelInfo(
                clientAddress: "fd00::2",
                clientNetmask: "ffff:ffff:ffff:ffff::",
                clientMTU: 1_000,
                serverAddress: "fd00::1",
                serverRSDPort: 58_783
            )
            XCTAssertThrowsError(try RemotePairingNetworkExtensionSettings.make(from: info)) {
                XCTAssertEqual(
                    $0 as? RemotePairingNetworkExtensionSettings.SettingsError,
                    .invalidMTU
                )
            }
        }
    }
#endif
