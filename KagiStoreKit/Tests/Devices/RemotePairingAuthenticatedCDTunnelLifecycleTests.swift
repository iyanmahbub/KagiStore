//
//  RemotePairingAuthenticatedCDTunnelLifecycleTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import CryptoKit
import Foundation
import XCTest
#if canImport(Network) && canImport(Security)
    import Network
    @testable import KagiStoreKit

    final class RemotePairingAuthenticatedCDTunnelLifecycleTests: XCTestCase {
        private final class FakeNegotiator: RemotePairingTunnelListenerNegotiating, @unchecked Sendable {
            var listenerResponse: RemotePairingTunnelListenerResponse? = RemotePairingTunnelListenerResponse(
                port: 49152,
                deviceRawPublicKey: Data(repeating: 0xA5, count: 65),
                serviceName: "com.apple.coredevice.tunnel"
            )
            private(set) var cancelled = false

            func start(
                after pairVerifySession: RemotePairingPairVerifySession,
                timeout: TimeInterval,
                completion: @escaping @Sendable (Result<UInt16, Error>) -> Void
            ) {
                completion(.success(49152))
            }

            func cancel() { cancelled = true }
        }

        private final class FakeTunnel: RemotePairingPSKTunnel, @unchecked Sendable {
            private(set) var cancelled = false
            private(set) var sent: Data?
            var connectResult: Result<Void, Error> = .success(())
            var response: Data

            init(response: Data) { self.response = response }

            func connect(
                timeout: TimeInterval,
                completion: @escaping @Sendable (Result<Void, Error>) -> Void
            ) {
                completion(connectResult)
            }

            func send(_ data: Data, completion: @escaping @Sendable (Result<Void, Error>) -> Void) {
                sent = data
                completion(.success(()))
            }

            func receive(
                maximumLength: Int,
                completion: @escaping @Sendable (Result<Data, Error>) -> Void
            ) {
                completion(.success(response))
            }

            func cancel() { cancelled = true }
        }

        private func verifiedPairVerifySession() throws -> RemotePairingPairVerifySession {
            let hostSigning = Curve25519.Signing.PrivateKey()
            let peerSigning = Curve25519.Signing.PrivateKey()
            let peerIdentifier = "paired-device"
            let credential = try RemotePairingPairVerifyCredential(
                hostIdentifier: "paired-host",
                hostPrivateKey: hostSigning.rawRepresentation,
                peerIdentifier: peerIdentifier,
                peerPublicKey: peerSigning.publicKey.rawRepresentation
            )
            let session = RemotePairingPairVerifySession(credential: credential)
            let state1 = try session.begin()
            let state1Items = try TLV8.decode([UInt8](state1))
            let hostEphemeral = Data(try XCTUnwrap(TLV8.value(of: 0x03, in: state1Items)))
            let deviceEphemeral = Curve25519.KeyAgreement.PrivateKey()
            let hostPublic = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: hostEphemeral)
            let shared = try deviceEphemeral.sharedSecretFromKeyAgreement(with: hostPublic)
            let key = HKDF<SHA512>.deriveKey(
                inputKeyMaterial: shared,
                salt: Data("Pair-Verify-Encrypt-Salt".utf8),
                info: Data("Pair-Verify-Encrypt-Info".utf8),
                outputByteCount: 32
            )
            let devicePublic = Data(deviceEphemeral.publicKey.rawRepresentation)
            let transcript = devicePublic + Data(peerIdentifier.utf8) + hostEphemeral
            let signature = try peerSigning.signature(for: transcript)
            let proof = Data(
                TLV8.encode([
                    TLV8.Item(type: 0x01, string: peerIdentifier),
                    TLV8.Item(type: 0x0A, value: Array(signature)),
                ]))
            let nonce = try ChaChaPoly.Nonce(
                data: Data([0, 0, 0, 0]) + Data("PV-Msg02".utf8)
            )
            let sealed = try ChaChaPoly.seal(proof, using: key, nonce: nonce)
            let state2 = Data(
                TLV8.encode([
                    TLV8.Item(type: 0x06, value: [0x02]),
                    TLV8.Item(type: 0x03, value: Array(devicePublic)),
                    TLV8.Item(type: 0x05, value: Array(sealed.ciphertext + sealed.tag)),
                ]))
            _ = try session.receiveDeviceMessage(state2)
            _ = try session.receiveDeviceMessage(
                Data(
                    TLV8.encode([
                        TLV8.Item(type: 0x06, value: [0x04])
                    ])))
            return session
        }

        private actor FakePacketRoute: RemotePairingCDTunnelPacketRoute {
            enum RouteError: Error { case rejected }
            private(set) var activated = false
            private(set) var closed = false
            private var shouldFail = false

            func setFailure() { shouldFail = true }

            func activate(using info: RemotePairingCDTunnelInfo) async throws {
                guard !shouldFail, info.clientMTU >= 1_280 else { throw RouteError.rejected }
                activated = true
            }

            func isActive() async -> Bool {
                activated && !closed && !shouldFail
            }

            func close() async {
                closed = true
            }
        }

        private func cdtunnelResponse() throws -> Data {
            let body = try JSONSerialization.data(withJSONObject: [
                "clientParameters": [
                    "address": "fd00::1",
                    "netmask": "ffff:ffff:ffff:ffff::",
                    "mtu": 1500,
                ],
                "serverAddress": "fd00::2",
                "serverRSDPort": 58783,
            ])
            return try RemotePairingCDTunnelCodec.frame(body: body)
        }

        func testEstablishRunsTLSThenCDTunnelAndExposesOnlyNegotiatedEndpoint() async throws {
            let pairVerify = try verifiedPairVerifySession()
            let negotiator = FakeNegotiator()
            let tunnel = FakeTunnel(response: try cdtunnelResponse())
            let lifecycle = RemotePairingAuthenticatedCDTunnelLifecycle(
                pairVerifySession: pairVerify,
                controlHost: NWEndpoint.Host("127.0.0.1"),
                listenerNegotiator: negotiator,
                tunnelFactory: { _, _, secret in
                    XCTAssertEqual(secret.count, 32)
                    return tunnel
                }
            )

            let info = try await lifecycle.establish()
            XCTAssertEqual(info.serverAddress, "fd00::2")
            XCTAssertEqual(info.serverRSDPort, 58783)
            let handshakeState = await lifecycle.state
            XCTAssertEqual(handshakeState, .readyForPacketRoute)
            do {
                _ = try await lifecycle.makeRSDRouteAuthorization(expectedDeviceUDID: "device-udid")
                XCTFail("RSD authority must remain unavailable before packet-route activation")
            } catch {}
            let route = FakePacketRoute()
            try await lifecycle.activatePacketRoute(using: route)
            let readyState = await lifecycle.state
            let authorization = try await lifecycle.makeRSDRouteAuthorization(
                expectedDeviceUDID: "device-udid"
            )
            XCTAssertEqual(readyState, .ready)
            XCTAssertEqual(authorization.expectedDeviceUDID, "device-udid")
            XCTAssertEqual(authorization.endpoint.host, "fd00::2")
            XCTAssertEqual(authorization.endpoint.port, 58783)
            let routeActivated = await route.activated
            XCTAssertTrue(routeActivated)
            XCTAssertEqual(Data(tunnel.sent?.prefix(8) ?? Data()), Data("CDTunnel".utf8))
            XCTAssertFalse(tunnel.cancelled)
        }

        func testInvalidTimeoutIsRejectedBeforeOpeningTunnel() async throws {
            let pairVerify = try verifiedPairVerifySession()
            let negotiator = FakeNegotiator()
            let tunnel = FakeTunnel(response: try cdtunnelResponse())
            let lifecycle = RemotePairingAuthenticatedCDTunnelLifecycle(
                pairVerifySession: pairVerify,
                controlHost: NWEndpoint.Host("127.0.0.1"),
                listenerNegotiator: negotiator,
                tunnelFactory: { _, _, _ in tunnel }
            )

            do {
                _ = try await lifecycle.establish(listenerTimeout: .infinity)
                XCTFail("Invalid timeout must be rejected")
            } catch {
                XCTAssertEqual(
                    error as? RemotePairingAuthenticatedCDTunnelLifecycle.LifecycleError,
                    .invalidTimeout
                )
            }
            let state = await lifecycle.state
            XCTAssertEqual(state, .idle)
            XCTAssertNil(tunnel.sent)
        }

        func testMalformedCDTunnelResponseClosesAuthenticatedStream() async throws {
            let pairVerify = try verifiedPairVerifySession()
            let negotiator = FakeNegotiator()
            let tunnel = FakeTunnel(response: Data("not-a-CDTunnel-frame".utf8))
            let lifecycle = RemotePairingAuthenticatedCDTunnelLifecycle(
                pairVerifySession: pairVerify,
                controlHost: NWEndpoint.Host("127.0.0.1"),
                listenerNegotiator: negotiator,
                tunnelFactory: { _, _, _ in tunnel }
            )

            do {
                _ = try await lifecycle.establish()
                XCTFail("Malformed CDTunnel response must fail")
            } catch {
                XCTAssertTrue(tunnel.cancelled)
                let state = await lifecycle.state
                if case .failed = state {
                } else {
                    XCTFail("Lifecycle must enter failed state")
                }
            }
        }

        func testCancellationClearsNegotiatedEndpoint() async throws {
            let pairVerify = try verifiedPairVerifySession()
            let negotiator = FakeNegotiator()
            let tunnel = FakeTunnel(response: try cdtunnelResponse())
            let lifecycle = RemotePairingAuthenticatedCDTunnelLifecycle(
                pairVerifySession: pairVerify,
                controlHost: NWEndpoint.Host("127.0.0.1"),
                listenerNegotiator: negotiator,
                tunnelFactory: { _, _, _ in tunnel }
            )
            _ = try await lifecycle.establish()
            let route = FakePacketRoute()
            try await lifecycle.activatePacketRoute(using: route)
            let authorization = try await lifecycle.makeRSDRouteAuthorization(
                expectedDeviceUDID: "device-udid"
            )
            await lifecycle.cancel()
            do {
                try await authorization.validate()
                XCTFail("Cancellation must revoke previously issued RSD authority")
            } catch {}
            let state = await lifecycle.state
            XCTAssertEqual(state, .cancelled)
            do {
                _ = try await lifecycle.makeRSDRouteAuthorization(expectedDeviceUDID: "device-udid")
                XCTFail("Cancelled lifecycle must not expose RSD authority")
            } catch {}
            XCTAssertTrue(tunnel.cancelled)
            let routeClosed = await route.closed
            XCTAssertTrue(routeClosed)
        }

        func testPacketRouteFailureRevokesPreviouslyIssuedAuthorization() async throws {
            let pairVerify = try verifiedPairVerifySession()
            let negotiator = FakeNegotiator()
            let tunnel = FakeTunnel(response: try cdtunnelResponse())
            let lifecycle = RemotePairingAuthenticatedCDTunnelLifecycle(
                pairVerifySession: pairVerify,
                controlHost: NWEndpoint.Host("127.0.0.1"),
                listenerNegotiator: negotiator,
                tunnelFactory: { _, _, _ in tunnel }
            )
            _ = try await lifecycle.establish()
            let route = FakePacketRoute()
            try await lifecycle.activatePacketRoute(using: route)
            let authorization = try await lifecycle.makeRSDRouteAuthorization(
                expectedDeviceUDID: "device-udid"
            )
            await route.setFailure()
            do {
                try await authorization.validate()
                XCTFail("A stopped packet route must revoke previously issued authority")
            } catch {}
            let state = await lifecycle.state
            if case .failed = state {
            } else {
                XCTFail("Route loss must fail the owning lifecycle")
            }
            XCTAssertTrue(tunnel.cancelled)
            let routeClosed = await route.closed
            XCTAssertTrue(routeClosed)
        }

        func testPacketRouteFailureNeverExposesRSDAndClosesTunnel() async throws {
            let pairVerify = try verifiedPairVerifySession()
            let negotiator = FakeNegotiator()
            let tunnel = FakeTunnel(response: try cdtunnelResponse())
            let lifecycle = RemotePairingAuthenticatedCDTunnelLifecycle(
                pairVerifySession: pairVerify,
                controlHost: NWEndpoint.Host("127.0.0.1"),
                listenerNegotiator: negotiator,
                tunnelFactory: { _, _, _ in tunnel }
            )
            _ = try await lifecycle.establish()
            let route = FakePacketRoute()
            await route.setFailure()
            do {
                try await lifecycle.activatePacketRoute(using: route)
                XCTFail("A failed packet route must not promote the session")
            } catch {}
            let state = await lifecycle.state
            if case .failed = state {
            } else {
                XCTFail("The lifecycle must fail closed when route activation fails")
            }
            let routeClosed = await route.closed
            XCTAssertTrue(routeClosed)
            XCTAssertTrue(tunnel.cancelled)
            do {
                _ = try await lifecycle.makeRSDRouteAuthorization(expectedDeviceUDID: "device-udid")
                XCTFail("Failed packet route must not expose RSD authority")
            } catch {}
        }
    }
#endif
