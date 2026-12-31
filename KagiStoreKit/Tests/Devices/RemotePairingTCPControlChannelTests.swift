//
//  RemotePairingTCPControlChannelTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import XCTest
#if canImport(Network)
    import Network
    @testable import KagiStoreKit

    final class RemotePairingTCPControlChannelTests: XCTestCase {
        func testChannelStartsIdleAndCanBeCancelled() {
            let channel = RemotePairingTCPControlChannel(
                endpoint: .hostPort(host: "127.0.0.1", port: 9))
            XCTAssertEqual(channel.state, .idle)
            channel.cancel()
            XCTAssertEqual(channel.state, .cancelled)
        }

        func testSendIsRefusedBeforeConnectionIsReady() {
            let channel = RemotePairingTCPControlChannel(
                endpoint: .hostPort(host: "127.0.0.1", port: 9))
            let expectation = expectation(description: "send refused")
            channel.send(root: .object([:])) { result in
                guard case .failure(let error) = result else {
                    return XCTFail("a disconnected channel must refuse sends")
                }
                XCTAssertEqual(error as? RemotePairingTCPControlChannel.ChannelError, .notConnected)
                expectation.fulfill()
            }
            wait(for: [expectation], timeout: 1)
            channel.cancel()
        }

        func testReceiveIsRefusedBeforeConnectionIsReady() {
            let channel = RemotePairingTCPControlChannel(
                endpoint: .hostPort(host: "127.0.0.1", port: 9))
            let expectation = expectation(description: "receive refused")
            channel.receiveNext { result in
                guard case .failure(let error) = result else {
                    return XCTFail("a disconnected channel must refuse receives")
                }
                XCTAssertEqual(error as? RemotePairingTCPControlChannel.ChannelError, .notConnected)
                expectation.fulfill()
            }
            wait(for: [expectation], timeout: 1)
            channel.cancel()
        }
    }
#endif
