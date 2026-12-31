//
//  RemotePairingTunnelSessionTests.swift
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

    final class RemotePairingTunnelSessionTests: XCTestCase {
        private final class FakeNegotiator: RemotePairingTunnelListenerNegotiating, @unchecked Sendable {
            private let lock = NSLock()
            var result: Result<UInt16, Error>?
            var listenerResponse: RemotePairingTunnelListenerResponse?
            private(set) var starts = 0
            private(set) var cancelled = false
            private var pending: (@Sendable (Result<UInt16, Error>) -> Void)?

            func start(
                after pairVerifySession: RemotePairingPairVerifySession,
                timeout: TimeInterval,
                completion: @escaping @Sendable (Result<UInt16, Error>) -> Void
            ) {
                lock.lock()
                starts += 1
                pending = completion
                let result = self.result
                lock.unlock()
                if let result { completion(result) }
            }

            func resolve(_ result: Result<UInt16, Error>) {
                lock.lock()
                let callback = pending
                pending = nil
                lock.unlock()
                callback?(result)
            }

            func cancel() {
                lock.lock()
                cancelled = true
                pending = nil
                lock.unlock()
            }
        }

        private final class FakeTunnel: RemotePairingPSKTunnel, @unchecked Sendable {
            private let lock = NSLock()
            var connectResult: Result<Void, Error> = .success(())
            private(set) var cancelled = false
            private(set) var sent: Data?
            private(set) var connected = false

            func connect(
                timeout: TimeInterval,
                completion: @escaping @Sendable (Result<Void, Error>) -> Void
            ) {
                lock.lock()
                connected = true
                let result = connectResult
                lock.unlock()
                completion(result)
            }

            func send(_ data: Data, completion: @escaping @Sendable (Result<Void, Error>) -> Void) {
                lock.lock()
                sent = data
                lock.unlock()
                completion(.success(()))
            }

            func receive(
                maximumLength: Int,
                completion: @escaping @Sendable (Result<Data, Error>) -> Void
            ) {
                completion(.success(Data("reply".utf8)))
            }

            func cancel() {
                lock.lock()
                cancelled = true
                lock.unlock()
            }
        }

        private final class FakeTunnelFactory: @unchecked Sendable {
            let tunnel: FakeTunnel
            private let lock = NSLock()
            private(set) var requestedPort: UInt16?
            private(set) var receivedSecret: Data?

            init(tunnel: FakeTunnel) { self.tunnel = tunnel }

            func make(host: NWEndpoint.Host, port: UInt16, secret: Data) throws -> any RemotePairingPSKTunnel {
                lock.lock()
                requestedPort = port
                receivedSecret = secret
                lock.unlock()
                return tunnel
            }
        }

        private struct VerifiedFixture {
            let session: RemotePairingPairVerifySession
            let sharedSecret: Data
        }

        private func verifiedFixture() throws -> VerifiedFixture {
            let hostSigning = Curve25519.Signing.PrivateKey()
            let peerSigning = Curve25519.Signing.PrivateKey()
            let peerID = "paired-device"
            let credential = try RemotePairingPairVerifyCredential(
                hostIdentifier: "paired-host",
                hostPrivateKey: hostSigning.rawRepresentation,
                peerIdentifier: peerID,
                peerPublicKey: peerSigning.publicKey.rawRepresentation)
            let session = RemotePairingPairVerifySession(credential: credential)
            let state1 = try session.begin()
            let state1Items = try TLV8.decode([UInt8](state1))
            let hostEphemeral = Data(try XCTUnwrap(TLV8.value(of: 0x03, in: state1Items)))
            let deviceEphemeral = Curve25519.KeyAgreement.PrivateKey()
            let hostPublic = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: hostEphemeral)
            let shared = try deviceEphemeral.sharedSecretFromKeyAgreement(with: hostPublic)
            let secret = shared.withUnsafeBytes { Data($0) }
            let verifyKey = HKDF<SHA512>.deriveKey(
                inputKeyMaterial: shared,
                salt: Data("Pair-Verify-Encrypt-Salt".utf8),
                info: Data("Pair-Verify-Encrypt-Info".utf8),
                outputByteCount: 32)
            let devicePublic = Data(deviceEphemeral.publicKey.rawRepresentation)
            let transcript = devicePublic + Data(peerID.utf8) + hostEphemeral
            let signature = try peerSigning.signature(for: transcript)
            let proof = Data(
                TLV8.encode([
                    TLV8.Item(type: 0x01, string: peerID),
                    TLV8.Item(type: 0x0A, value: Array(signature)),
                ]))
            let nonce = try ChaChaPoly.Nonce(data: Data([0, 0, 0, 0]) + Data("PV-Msg02".utf8))
            let sealed = try ChaChaPoly.seal(proof, using: verifyKey, nonce: nonce)
            let encrypted = sealed.ciphertext + sealed.tag
            let state2 = Data(
                TLV8.encode([
                    TLV8.Item(type: 0x06, value: [0x02]),
                    TLV8.Item(type: 0x03, value: Array(devicePublic)),
                    TLV8.Item(type: 0x05, value: Array(encrypted)),
                ]))
            _ = try session.receiveDeviceMessage(state2)
            _ = try session.receiveDeviceMessage(
                Data(
                    TLV8.encode([
                        TLV8.Item(type: 0x06, value: [0x04])
                    ])))
            XCTAssertEqual(session.state, .verified)
            return VerifiedFixture(session: session, sharedSecret: secret)
        }

        func testConnectNegotiatesListenerThenEstablishesPSKTunnelAndForwardsIO() throws {
            let fixture = try verifiedFixture()
            let negotiator = FakeNegotiator()
            negotiator.result = .success(49152)
            negotiator.listenerResponse = RemotePairingTunnelListenerResponse(
                port: 49152,
                deviceRawPublicKey: Data(repeating: 0xA5, count: 65),
                serviceName: "com.apple.coredevice.tunnel"
            )
            let tunnel = FakeTunnel()
            let factory = FakeTunnelFactory(tunnel: tunnel)
            let session = RemotePairingTunnelSession(
                pairVerifySession: fixture.session,
                host: NWEndpoint.Host("127.0.0.1"),
                negotiator: negotiator,
                tunnelFactory: { host, port, secret in
                    try factory.make(host: host, port: port, secret: secret)
                })
            let connected = expectation(description: "TLS tunnel ready")
            session.connect { result in
                if case .failure(let error) = result { XCTFail("unexpected failure: \(error)") }
                connected.fulfill()
            }
            wait(for: [connected], timeout: 1)

            XCTAssertEqual(session.state, .ready(port: 49152))
            XCTAssertEqual(session.listenerResponse?.serviceName, "com.apple.coredevice.tunnel")
            XCTAssertEqual(session.listenerResponse?.deviceRawPublicKey.count, 65)
            XCTAssertEqual(factory.requestedPort, 49152)
            XCTAssertEqual(factory.receivedSecret, fixture.sharedSecret)
            XCTAssertTrue(tunnel.connected)

            let sent = expectation(description: "send forwarded")
            session.send(Data("request".utf8)) { result in
                if case .failure(let error) = result { XCTFail("send failed: \(error)") }
                sent.fulfill()
            }
            wait(for: [sent], timeout: 1)
            XCTAssertEqual(tunnel.sent, Data("request".utf8))

            let received = expectation(description: "receive forwarded")
            session.receive { result in
                XCTAssertEqual(try? result.get(), Data("reply".utf8))
                received.fulfill()
            }
            wait(for: [received], timeout: 1)
        }

        func testRejectsUnverifiedPairVerifyBeforeNegotiatingListener() throws {
            let host = Curve25519.Signing.PrivateKey()
            let peer = Curve25519.Signing.PrivateKey()
            let credential = try RemotePairingPairVerifyCredential(
                hostIdentifier: "host", hostPrivateKey: host.rawRepresentation,
                peerIdentifier: "peer", peerPublicKey: peer.publicKey.rawRepresentation)
            let unverified = RemotePairingPairVerifySession(credential: credential)
            let negotiator = FakeNegotiator()
            let session = RemotePairingTunnelSession(
                pairVerifySession: unverified,
                host: NWEndpoint.Host("127.0.0.1"),
                negotiator: negotiator)
            let rejected = expectation(description: "unverified rejected")
            session.connect { result in
                guard case .failure(let error) = result else {
                    return XCTFail("unverified Pair-Verify must be rejected")
                }
                XCTAssertEqual(error as? RemotePairingTunnelSession.SessionError, .invalidPairVerifySession)
                rejected.fulfill()
            }
            wait(for: [rejected], timeout: 1)
            XCTAssertEqual(negotiator.starts, 0)
        }

        func testTLSFailureClosesNegotiatorAndTunnel() throws {
            struct TestFailure: Error {}
            let fixture = try verifiedFixture()
            let negotiator = FakeNegotiator()
            negotiator.result = .success(49153)
            let tunnel = FakeTunnel()
            tunnel.connectResult = .failure(TestFailure())
            let factory = FakeTunnelFactory(tunnel: tunnel)
            let session = RemotePairingTunnelSession(
                pairVerifySession: fixture.session,
                host: NWEndpoint.Host("127.0.0.1"),
                negotiator: negotiator,
                tunnelFactory: { host, port, secret in
                    try factory.make(host: host, port: port, secret: secret)
                })
            let failed = expectation(description: "TLS failure propagated")
            session.connect { result in
                guard case .failure = result else {
                    return XCTFail("TLS failure must be propagated")
                }
                failed.fulfill()
            }
            wait(for: [failed], timeout: 1)
            if case .failed = session.state {} else { XCTFail("session must fail closed") }
            XCTAssertTrue(negotiator.cancelled)
            XCTAssertTrue(tunnel.cancelled)
        }

        func testSecondConnectCannotReplaceAnActiveNegotiation() throws {
            let fixture = try verifiedFixture()
            let negotiator = FakeNegotiator()
            let session = RemotePairingTunnelSession(
                pairVerifySession: fixture.session,
                host: NWEndpoint.Host("127.0.0.1"),
                negotiator: negotiator)
            let first = expectation(description: "first attempt remains active")
            session.connect { result in
                guard case .failure = result else {
                    return XCTFail("cancelling the second call must not complete the first")
                }
                first.fulfill()
            }
            let second = expectation(description: "second attempt rejected")
            session.connect(listenerTimeout: .infinity) { result in
                guard case .failure(let error) = result else {
                    return XCTFail("a second attempt must be rejected")
                }
                XCTAssertEqual(error as? RemotePairingTunnelSession.SessionError, .alreadyStarted)
                second.fulfill()
            }
            XCTAssertFalse(negotiator.cancelled)
            session.cancel()
            wait(for: [first, second], timeout: 1)
            XCTAssertTrue(negotiator.cancelled)
        }

        func testCancellationIgnoresLateListenerResponse() throws {
            let fixture = try verifiedFixture()
            let negotiator = FakeNegotiator()
            let tunnel = FakeTunnel()
            let factory = FakeTunnelFactory(tunnel: tunnel)
            let session = RemotePairingTunnelSession(
                pairVerifySession: fixture.session,
                host: NWEndpoint.Host("127.0.0.1"),
                negotiator: negotiator,
                tunnelFactory: { host, port, secret in
                    try factory.make(host: host, port: port, secret: secret)
                })
            let cancelled = expectation(description: "cancel callback")
            session.connect { result in
                guard case .failure(let error) = result else {
                    return XCTFail("cancellation must fail the pending connect")
                }
                XCTAssertEqual(error as? RemotePairingTunnelSession.SessionError, .cancelled)
                cancelled.fulfill()
            }
            session.cancel()
            negotiator.resolve(.success(49154))
            wait(for: [cancelled], timeout: 1)
            XCTAssertEqual(session.state, .cancelled)
            XCTAssertNil(factory.requestedPort)
            XCTAssertFalse(tunnel.connected)
        }
    }
#endif
