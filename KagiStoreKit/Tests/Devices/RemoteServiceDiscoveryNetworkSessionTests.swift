//
//  RemoteServiceDiscoveryNetworkSessionTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import Foundation
import XCTest
@testable import KagiStoreKit

final class RemoteServiceDiscoveryNetworkSessionTests: XCTestCase {
    private let expectedUDID = "00008030-001C195E0E91802E"

    func testRSDCatalogueMustMatchTrustedPairingUDID() throws {
        let catalogue = try makeCatalogue(udid: expectedUDID)
        XCTAssertEqual(
            try RemoteServiceDiscoveryNetworkClient.validateDeviceIdentity(
                catalogue: catalogue, expectedDeviceUDID: expectedUDID.lowercased()
            ),
            expectedUDID
        )
    }

    func testRSDCatalogueRejectsDifferentDeviceIdentity() throws {
        let catalogue = try makeCatalogue(udid: expectedUDID)
        XCTAssertThrowsError(
            try RemoteServiceDiscoveryNetworkClient.validateDeviceIdentity(
                catalogue: catalogue,
                expectedDeviceUDID: "00008020-AAAAAAAAAAAAAAAA"
            )
        ) { error in
            XCTAssertEqual(
                error as? RemoteServiceDiscoveryNetworkClient.ClientError,
                .deviceIdentityMismatch(
                    expected: "00008020-AAAAAAAAAAAAAAAA", actual: self.expectedUDID
                )
            )
        }
    }

    func testRSDCatalogueRequiresDeviceIdentity() throws {
        let catalogue = try makeCatalogue(udid: nil)
        XCTAssertThrowsError(
            try RemoteServiceDiscoveryNetworkClient.validateDeviceIdentity(
                catalogue: catalogue, expectedDeviceUDID: expectedUDID
            )
        ) { error in
            XCTAssertEqual(
                error as? RemoteServiceDiscoveryNetworkClient.ClientError,
                .missingDeviceIdentifier
            )
        }
    }

    func testRSDIdentityInputRejectsWhitespaceAndEmptyValues() throws {
        let catalogue = try makeCatalogue(udid: expectedUDID)
        for invalid in ["", " \(expectedUDID)", "\(expectedUDID) "] {
            XCTAssertThrowsError(
                try RemoteServiceDiscoveryNetworkClient.validateDeviceIdentity(
                    catalogue: catalogue, expectedDeviceUDID: invalid
                )
            )
        }
    }

    private func makeCatalogue(udid: String?) throws -> RemoteServiceDiscoveryCatalogue {
        var properties: [String: Any] = ["ProductType": "iPhone16,1"]
        if let udid { properties["UniqueDeviceID"] = udid }
        let payload: [String: Any] = [
            "MessageType": "Handshake",
            "MessagingProtocolVersion": 7,
            "Properties": properties,
            "Services": [:],
        ]
        return try RemoteServiceDiscoveryCatalogue.decodeHandshakePayload(
            JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        )
    }
}

#if canImport(Network)
    @preconcurrency import Network

    extension RemoteServiceDiscoveryNetworkSessionTests {
        func testNetworkRemoteXPCStreamRejectsInvalidEndpoint() {
            XCTAssertThrowsError(
                try NetworkRemoteXPCByteStream(host: "", port: 58_783)
            )
            XCTAssertThrowsError(
                try NetworkRemoteXPCByteStream(host: "127.0.0.1", port: 0)
            )
        }

        func testNetworkRemoteXPCStreamRefusesIOBeforeConnect() async throws {
            let stream = try NetworkRemoteXPCByteStream(host: "127.0.0.1", port: 1)
            do {
                try await stream.send(Data([0x01]))
                XCTFail("send before connect must fail")
            } catch {
                XCTAssertEqual(
                    error as? NetworkRemoteXPCByteStream.StreamError, .notConnected
                )
            }
            do {
                _ = try await stream.receiveExactly(1)
                XCTFail("receive before connect must fail")
            } catch {
                XCTAssertEqual(
                    error as? NetworkRemoteXPCByteStream.StreamError, .notConnected
                )
            }
            stream.close()
        }

        func testNetworkRemoteXPCStreamRejectsInvalidReadLength() async throws {
            let stream = try NetworkRemoteXPCByteStream(host: "127.0.0.1", port: 1)
            do {
                _ = try await stream.receiveExactly(0)
                XCTFail("zero-byte read must fail")
            } catch {
                XCTAssertEqual(
                    error as? NetworkRemoteXPCByteStream.StreamError, .invalidReadCount
                )
            }
            stream.close()
        }
    }
#endif
