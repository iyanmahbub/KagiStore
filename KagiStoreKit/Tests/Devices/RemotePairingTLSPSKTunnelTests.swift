//
//  RemotePairingTLSPSKTunnelTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import Foundation
import XCTest
#if canImport(Network) && canImport(Security)
    @testable import KagiStoreKit

    final class RemotePairingTLSPSKTunnelTests: XCTestCase {
        func testRejectsEmptyListenerPort() {
            XCTAssertThrowsError(
                try RemotePairingTLSPSKTunnel(
                    host: NWEndpoint.Host("127.0.0.1"),
                    port: 0,
                    pairVerifySharedSecret: Data(repeating: 7, count: 32)))
        }

        func testRejectsNonPairVerifySizedSecret() {
            XCTAssertThrowsError(
                try RemotePairingTLSPSKTunnel(
                    host: NWEndpoint.Host("127.0.0.1"),
                    port: 49152,
                    pairVerifySharedSecret: Data(repeating: 7, count: 31)))
        }

        func testOffersOnlyDocumentedPSKCipherSuites() {
            XCTAssertEqual(
                RemotePairingTLSPSKTunnel.supportedCipherSuiteIDs,
                [0x00AF, 0x00A8])
        }

        func testStartsIdleAndCanBeCancelledWithoutConnecting() throws {
            let tunnel = try RemotePairingTLSPSKTunnel(
                host: NWEndpoint.Host("127.0.0.1"),
                port: 49152,
                pairVerifySharedSecret: Data(repeating: 7, count: 32))
            XCTAssertEqual(tunnel.state, .idle)
            tunnel.cancel()
            XCTAssertEqual(tunnel.state, .cancelled)
        }

        func testReadLengthIsBounded() throws {
            let tunnel = try RemotePairingTLSPSKTunnel(
                host: NWEndpoint.Host("127.0.0.1"),
                port: 49152,
                pairVerifySharedSecret: Data(repeating: 7, count: 32))
            let expectation = expectation(description: "invalid read length")
            tunnel.receive(maximumLength: 0) { result in
                guard case .failure(let error) = result else {
                    return XCTFail("zero-length read must be rejected")
                }
                XCTAssertEqual(
                    error as? RemotePairingTLSPSKTunnel.TunnelError,
                    .invalidReadLength)
                expectation.fulfill()
            }
            wait(for: [expectation], timeout: 1)
            tunnel.cancel()
        }
    }
#endif
