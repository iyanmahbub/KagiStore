//
//  RemotePairingCDTunnelSessionTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
@testable import KagiStoreKit

#if canImport(Network) && canImport(Security)
    final class RemotePairingCDTunnelSessionTests: XCTestCase {
        private final class FakeTunnel: RemotePairingPSKTunnel, @unchecked Sendable {
            private let lock = NSLock()
            private(set) var sent: Data?
            private(set) var cancelled = false
            var response: Data

            init(response: Data) { self.response = response }

            func connect(timeout: TimeInterval, completion: @escaping @Sendable (Result<Void, Error>) -> Void) {
                completion(.success(()))
            }
            func send(_ data: Data, completion: @escaping @Sendable (Result<Void, Error>) -> Void) {
                lock.lock(); sent = data; lock.unlock()
                completion(.success(()))
            }
            func receive(maximumLength: Int, completion: @escaping @Sendable (Result<Data, Error>) -> Void) {
                completion(.success(response))
            }
            func cancel() {
                lock.lock(); cancelled = true; lock.unlock()
            }
        }

        private func framedResponse() throws -> Data {
            let body = try JSONSerialization.data(withJSONObject: [
                "clientParameters": [
                    "address": "fd00::1",
                    "netmask": "ffff:ffff:ffff:ffff::",
                    "mtu": 1500,
                ],
                "serverAddress": "fd00::2",
                "serverRSDPort": 58783,
            ])
            return try RemotePairingCDTunnelCodec.frame(body: body) + Data([0x60, 0x00])
        }

        func testEstablishReturnsNegotiatedParametersAndKeepsStreamOpen() async throws {
            let tunnel = FakeTunnel(response: try framedResponse())
            let session = RemotePairingCDTunnelSession(tunnel: tunnel)

            let info = try await session.establish()
            let state = await session.state
            let trailingBytes = await session.trailingBytes

            XCTAssertEqual(info.clientAddress, "fd00::1")
            XCTAssertEqual(info.clientMTU, 1500)
            XCTAssertEqual(info.serverRSDPort, 58783)
            XCTAssertEqual(state, .ready)
            XCTAssertEqual(trailingBytes, Data([0x60, 0x00]))
            XCTAssertFalse(tunnel.cancelled)
            XCTAssertEqual(Data(tunnel.sent?.prefix(8) ?? Data()), Data("CDTunnel".utf8))
        }

        func testMalformedResponseFailsClosedAndClosesStream() async {
            let tunnel = FakeTunnel(response: Data("invalid".utf8))
            let session = RemotePairingCDTunnelSession(tunnel: tunnel)

            do {
                _ = try await session.establish()
                XCTFail("Malformed response must fail")
            } catch {
                XCTAssertTrue(tunnel.cancelled)
                let state = await session.state
                if case .failed = state {
                } else {
                    XCTFail("Session should enter failed state")
                }
            }
        }

        func testSecondEstablishIsRejected() async throws {
            let tunnel = FakeTunnel(response: try framedResponse())
            let session = RemotePairingCDTunnelSession(tunnel: tunnel)
            _ = try await session.establish()
            do {
                _ = try await session.establish()
                XCTFail("A completed session cannot be restarted")
            } catch {
                XCTAssertEqual(error as? RemotePairingCDTunnelSession.SessionError, .alreadyStarted)
            }
        }
    }
#endif
