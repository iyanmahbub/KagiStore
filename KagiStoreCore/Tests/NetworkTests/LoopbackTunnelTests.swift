// Copyright (c) KagiStore. All rights reserved.

import CryptoKit
import Foundation
import XCTest
@testable import KagiStoreNetwork

final class LoopbackTunnelTests: XCTestCase {
    func testBlake2sNoiseConstantsMatchConstruction() {
        XCTAssertEqual(
            LoopbackBlake2s.hash(Data("Noise_IKpsk2_25519_ChaChaPoly_BLAKE2s".utf8)).hexString,
            "60e26daef327efc02ec335e2a025d2d016eb4206f87277f52d38d1988b78cd36"
        )
        let chainingKey = LoopbackBlake2s.hash(Data("Noise_IKpsk2_25519_ChaChaPoly_BLAKE2s".utf8))
        let identifier = Data([
            0x57, 0x69, 0x72, 0x65, 0x47, 0x75, 0x61, 0x72,
            0x64, 0x20, 0x76, 0x31, 0x20, 0x7a, 0x78, 0x32,
            0x63, 0x34, 0x20, 0x4a, 0x61, 0x73, 0x6f, 0x6e,
            0x40, 0x7a, 0x78, 0x32, 0x63, 0x34, 0x2e, 0x63,
            0x6f, 0x6d,
        ])
        XCTAssertEqual(
            LoopbackBlake2s.hash(chainingKey + identifier).hexString,
            "2211b361081ac566691243db458ad5322d9c6c662293e8b70ee19c65ba079ef3"
        )
    }

    func testNoiseIKHandshakeAndEncryptedLoopbackPacketRoundTrip() throws {
        let identity = try LoopbackTunnelIdentity(
            serverPrivateKey: Data(repeating: 0x19, count: 32),
            clientPrivateKey: Data(repeating: 0x27, count: 32)
        )
        var responder = try LoopbackNoiseEngine(identity: identity)
        var client = try TestTunnelClient(identity: identity)
        let initiation = try client.beginHandshake()
        let response = try XCTUnwrap(responder.handle(initiation))
        try client.acceptHandshakeResponse(response)

        let request = client.transportPacket(
            source: [10, 7, 0, 10],
            destination: [10, 7, 0, 1]
        )
        let reflected = try XCTUnwrap(responder.handle(request))
        XCTAssertNil(responder.handle(request), "a replayed transport counter must be rejected")
        let clear = try client.openTransport(reflected)
        XCTAssertEqual(Array(clear[12..<16]), [10, 7, 0, 1])
        XCTAssertEqual(Array(clear[16..<20]), [10, 7, 0, 10])
    }

    func testReflectedIPv4PacketOnlyTargetsLoopbackAddress() throws {
        var packet = Data(repeating: 0, count: 28)
        packet[0] = 0x45
        packet[2] = 0
        packet[3] = 28
        packet[9] = 17
        packet.replaceSubrange(12..<16, with: [10, 7, 0, 10])
        packet.replaceSubrange(16..<20, with: [10, 7, 0, 1])
        packet.replaceSubrange(20..<28, with: [0x9c, 0x40, 0x9c, 0x41, 0, 8, 0, 0])

        let reflected = try XCTUnwrap(LoopbackNoiseEngine.reflectLoopbackIPv4Packet(packet))
        XCTAssertEqual(Array(reflected[12..<16]), [10, 7, 0, 1])
        XCTAssertEqual(Array(reflected[16..<20]), [10, 7, 0, 10])
        XCTAssertEqual(Array(reflected[20..<28]), Array(packet[20..<28]))

        packet[19] = 2
        XCTAssertNil(LoopbackNoiseEngine.reflectLoopbackIPv4Packet(packet))
    }

    func testGeneratedProfilesUseExpectedLoopbackRoutes() throws {
        let identity = try LoopbackTunnelIdentity(
            serverPrivateKey: Data(repeating: 0x31, count: 32),
            clientPrivateKey: Data(repeating: 0x72, count: 32)
        )
        let standard = identity.standardConfiguration(brandName: "Example Brand")
        XCTAssertTrue(standard.contains("Address = 10.7.0.10/24"))
        XCTAssertTrue(standard.contains("AllowedIPs = 10.7.1.1/32"))
        XCTAssertTrue(standard.contains("Endpoint = 127.0.0.1:51820"))
        XCTAssertTrue(standard.contains("PrivateKey = \(identity.clientPrivateKey.base64EncodedString())"))
        XCTAssertTrue(standard.contains("PublicKey = \(identity.serverPublicKey.base64EncodedString())"))
        XCTAssertEqual(identity.serverPublicKey.count, 32)
        XCTAssertEqual(identity.clientPublicKey.count, 32)

        let yaml = LoopbackYAMLProfile.yaml(brandName: "Example Brand")
        XCTAssertTrue(yaml.contains("loopback-address:\n    - 10.7.1.1"))
        XCTAssertTrue(yaml.contains("route-address:\n    - 10.7.0.0/16"))
        XCTAssertTrue(yaml.contains("inet4-route-address:\n    - 10.7.0.0/16"))
        XCTAssertTrue(yaml.contains("- MATCH,DIRECT"))
        XCTAssertFalse(yaml.contains("0.0.0.0/0"))
        XCTAssertTrue(yaml.contains("Example-Brand Loopback tunnel"))
    }

    func testUDPBindConflictIsClearAndActionable() {
        let status = LoopbackTunnelServer.Status.portInUse("Address already in use")
        XCTAssertTrue(status.message.contains("UDP port 51820 is already in use"))
        XCTAssertTrue(status.message.contains("Free the port and retry"))
        let mapped = InstallErrorMapper.map(rawCode: "UDP bind failed on 127.0.0.1:51820")
        XCTAssertEqual(mapped.category, .loopbackPortConflict)
        XCTAssertTrue(mapped.nextStep.contains("Stop the other VPN or tunnel"))
    }

    func testProfileExportsUseSanitizedDynamicBrandAndRequiredExtensions() throws {
        let identity = try LoopbackTunnelIdentity(
            serverPrivateKey: Data(repeating: 0x31, count: 32),
            clientPrivateKey: Data(repeating: 0x72, count: 32)
        )
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }

        let standardURL = try identity.exportStandardConfiguration(brandName: "Example / Brand", to: folder)
        let yamlURL = try LoopbackYAMLProfile.export(brandName: "Example / Brand", to: folder)
        XCTAssertEqual(standardURL.lastPathComponent, "Example-Brand-Loopback.conf")
        XCTAssertEqual(yamlURL.lastPathComponent, "Example-Brand-Loopback.yaml")
        XCTAssertEqual(
            try String(contentsOf: standardURL, encoding: .utf8),
            identity.standardConfiguration(brandName: "Example / Brand")
        )
        XCTAssertEqual(
            try String(contentsOf: yamlURL, encoding: .utf8),
            LoopbackYAMLProfile.yaml(brandName: "Example / Brand")
        )
    }

}

private struct TestTunnelClient {
    private static let construction = Data("Noise_IKpsk2_25519_ChaChaPoly_BLAKE2s".utf8)
    private static let identifier = Data([
        0x57, 0x69, 0x72, 0x65, 0x47, 0x75, 0x61, 0x72,
        0x64, 0x20, 0x76, 0x31, 0x20, 0x7a, 0x78, 0x32,
        0x63, 0x34, 0x20, 0x4a, 0x61, 0x73, 0x6f, 0x6e,
        0x40, 0x7a, 0x78, 0x32, 0x63, 0x34, 0x2e, 0x63,
        0x6f, 0x6d,
    ])
    private static let mac1Label = Data("mac1----".utf8)
    private static let psk = Data(repeating: 0, count: 32)

    private let identity: LoopbackTunnelIdentity
    private let ephemeralPrivate: Curve25519.KeyAgreement.PrivateKey
    private let senderIndex = Data([1, 2, 3, 4])
    private var pendingChainKey = Data()
    private var pendingHash = Data()
    private var serverIndex = Data()
    private var sendKey = Data()
    private var receiveKey = Data()
    private var sendCounter: UInt64 = 0

    init(identity: LoopbackTunnelIdentity) throws {
        self.identity = identity
        ephemeralPrivate = Curve25519.KeyAgreement.PrivateKey()
    }

    mutating func beginHandshake() throws -> Data {
        let clientPrivate = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: identity.clientPrivateKey)
        let ephemeralPublic = ephemeralPrivate.publicKey.rawRepresentation
        let serverPublic = identity.serverPublicKey
        let c0 = LoopbackBlake2s.hash(Self.construction)
        var chainKey = Self.kdf(c0, ephemeralPublic, count: 1)[0]
        let h0 = LoopbackBlake2s.hash(c0 + Self.identifier)
        var hash = LoopbackBlake2s.hash(LoopbackBlake2s.hash(h0 + serverPublic) + ephemeralPublic)
        let ephemeralDH = try Self.dh(ephemeralPrivate.rawRepresentation, serverPublic)
        let firstMix = Self.kdf(chainKey, ephemeralDH, count: 2)
        chainKey = firstMix[0]
        let encryptedStatic = try Self.seal(firstMix[1], identity.clientPublicKey, hash)
        hash = LoopbackBlake2s.hash(hash + encryptedStatic)
        let staticDH = try Self.dh(clientPrivate.rawRepresentation, serverPublic)
        let secondMix = Self.kdf(chainKey, staticDH, count: 2)
        chainKey = secondMix[0]
        let timestamp = Self.timestamp()
        let encryptedTimestamp = try Self.seal(secondMix[1], timestamp, hash)
        hash = LoopbackBlake2s.hash(hash + encryptedTimestamp)
        pendingChainKey = chainKey
        pendingHash = hash
        var packet = Data([1, 0, 0, 0])
        packet.append(senderIndex)
        packet.append(ephemeralPublic)
        packet.append(encryptedStatic)
        packet.append(encryptedTimestamp)
        let macKey = LoopbackBlake2s.hash(Self.mac1Label + serverPublic)
        packet.append(LoopbackBlake2s.keyedMAC(macKey, message: packet, outputLength: 16))
        packet.append(Data(repeating: 0, count: 16))
        return packet
    }

    mutating func acceptHandshakeResponse(_ packet: Data) throws {
        let bytes = [UInt8](packet)
        guard bytes.count == 92, Data(bytes[8..<12]) == senderIndex else {
            throw LoopbackTunnelError.handshakeRejected
        }
        let responderEphemeral = Data(bytes[12..<44])
        let firstMix = Self.kdf(pendingChainKey, responderEphemeral, count: 1)
        let hash = LoopbackBlake2s.hash(pendingHash + responderEphemeral)
        let ee = try Self.dh(ephemeralPrivate.rawRepresentation, responderEphemeral)
        let se = try Self.dh(identity.clientPrivateKey, responderEphemeral)
        var chainKey = Self.kdf(firstMix[0], ee, count: 1)[0]
        chainKey = Self.kdf(chainKey, se, count: 1)[0]
        let pskMix = Self.kdf(chainKey, Self.psk, count: 3)
        let updatedHash = LoopbackBlake2s.hash(hash + pskMix[1])
        guard try Self.open(pskMix[2], Data(bytes[44..<60]), updatedHash).isEmpty else {
            throw LoopbackTunnelError.handshakeRejected
        }
        let transport = Self.kdf(pskMix[0], Data(), count: 2)
        sendKey = transport[0]
        receiveKey = transport[1]
        serverIndex = Data(bytes[4..<8])
    }

    mutating func transportPacket(source: [UInt8], destination: [UInt8]) -> Data {
        var ipv4 = Data(repeating: 0, count: 28)
        ipv4[0] = 0x45
        ipv4[2] = 0
        ipv4[3] = 28
        ipv4[9] = 17
        ipv4.replaceSubrange(12..<16, with: source)
        ipv4.replaceSubrange(16..<20, with: destination)
        ipv4.replaceSubrange(20..<28, with: [0x9c, 0x40, 0x9c, 0x41, 0, 8, 0, 0])
        let counter = sendCounter.littleEndianBytes
        let encrypted = try! Self.seal(sendKey, ipv4, Data(), nonce: sendCounter)
        sendCounter &+= 1
        var packet = Data([4, 0, 0, 0])
        packet.append(serverIndex)
        packet.append(counter)
        packet.append(encrypted)
        return packet
    }

    func openTransport(_ packet: Data) throws -> Data {
        let bytes = [UInt8](packet)
        guard bytes.count >= 32, Data(bytes[4..<8]) == senderIndex else {
            throw LoopbackTunnelError.invalidPacket
        }
        guard let counter = UInt64(littleEndianBytes: bytes[8..<16]) else {
            throw LoopbackTunnelError.invalidPacket
        }
        return try Self.open(receiveKey, Data(bytes[16...]), Data(), nonce: counter)
    }

    private static func kdf(_ key: Data, _ input: Data, count: Int) -> [Data] {
        let first = LoopbackBlake2s.hmac(key, message: input)
        var previous = Data()
        var result: [Data] = []
        for number in 1...count {
            previous = LoopbackBlake2s.hmac(first, message: previous + Data([UInt8(number)]))
            result.append(previous)
        }
        return result
    }

    private static func dh(_ privateKey: Data, _ publicKey: Data) throws -> Data {
        let privateKey = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: privateKey)
        let publicKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: publicKey)
        return try privateKey.sharedSecretFromKeyAgreement(with: publicKey).withUnsafeBytes { Data($0) }
    }

    private static func seal(_ key: Data, _ plaintext: Data, _ aad: Data, nonce counter: UInt64 = 0) throws -> Data {
        let nonceData = Data(repeating: 0, count: 4) + counter.littleEndianBytes
        let box = try ChaChaPoly.seal(
            plaintext,
            using: SymmetricKey(data: key),
            nonce: ChaChaPoly.Nonce(data: nonceData),
            authenticating: aad
        )
        return box.ciphertext + box.tag
    }

    private static func open(_ key: Data, _ ciphertext: Data, _ aad: Data, nonce counter: UInt64 = 0) throws -> Data {
        let nonceData = Data(repeating: 0, count: 4) + counter.littleEndianBytes
        let box = try ChaChaPoly.SealedBox(
            nonce: ChaChaPoly.Nonce(data: nonceData),
            ciphertext: Data(ciphertext.dropLast(16)),
            tag: Data(ciphertext.suffix(16))
        )
        return try ChaChaPoly.open(box, using: SymmetricKey(data: key), authenticating: aad)
    }

    private static func timestamp() -> Data {
        let now = Date().timeIntervalSince1970
        let seconds = UInt64(now)
        var value = (0x4000_0000_0000_000a + seconds).bigEndian
        var result = withUnsafeBytes(of: &value) { Data($0) }
        var fraction = UInt32((now - Double(seconds)) * 1_000_000_000).bigEndian
        result.append(withUnsafeBytes(of: &fraction) { Data($0) })
        return result
    }
}

private extension Data {
    var hexString: String { map { String(format: "%02x", $0) }.joined() }
}

private extension UInt64 {
    var littleEndianBytes: Data {
        var value = littleEndian
        return withUnsafeBytes(of: &value) { Data($0) }
    }

    init?<C: Collection>(littleEndianBytes bytes: C) where C.Element == UInt8 {
        let bytes = Array(bytes)
        guard bytes.count == MemoryLayout<UInt64>.size else { return nil }
        self = bytes.enumerated().reduce(UInt64.zero) { value, element in
            value | (UInt64(element.element) << (element.offset * 8))
        }
    }
}
