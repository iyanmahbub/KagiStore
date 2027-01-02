//
//  LoopbackTunnelProbe.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import CryptoKit
import Foundation

/// The responder's answers to the three questions a self-test can ask without a
/// socket: does the hash still match the construction, does a handshake complete,
/// and is the reflection rule still the narrow one.
///
/// These live beside the responder rather than in the diagnostics screen because
/// the engine's types are internal on purpose: what leaves the module is a result,
/// never a handle onto the handshake state.
public enum LoopbackTunnelProbe {
    /// BLAKE2s of the Noise construction name, as the specification's vector has it.
    public static var constructionDigest: String {
        LoopbackBlake2s.hash(Data("Noise_IKpsk2_25519_ChaChaPoly_BLAKE2s".utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }

    /// Runs a full initiation/response handshake against the responder and opens
    /// one transport packet, returning whether every step agreed.
    public static var handshakeRoundTrips: Bool {
        let serverSeed = Data(repeating: 0x19, count: 32)
        let clientSeed = Data(repeating: 0x27, count: 32)
        guard
            let identity = try? LoopbackTunnelIdentity(
                serverPrivateKey: serverSeed, clientPrivateKey: clientSeed),
            var responder = try? LoopbackNoiseEngine(identity: identity),
            let started = Self.initiation(
                identity: identity, clientSeed: clientSeed, serverPublic: identity.serverPublicKey),
            let response = responder.handle(started.packet),
            let keys = Self.responseKeys(
                response: response, initiationState: started.state, identity: identity,
                clientSeed: clientSeed),
            // A transport packet the responder must open and reflect, proving the
            // keys both sides derived are the same keys.
            let reflected = responder.handle(
                Self.transportPacket(
                    serverIndex: keys.serverIndex, sendKey: keys.sendKey, counter: 0,
                    packet: Self.ipv4Packet(to: LoopbackTunnel.targetAddress) ?? Data()))
        else { return false }
        return Self.openTransport(
            reflected, clientIndex: keys.clientIndex, receiveKey: keys.receiveKey) != nil
    }

    /// What the responder does with a packet addressed to `destination`, or `nil`
    /// when it refuses to reflect it.
    public static func reflection(ofPacketTo destination: String) -> Data? {
        guard let packet = ipv4Packet(to: destination) else { return nil }
        return LoopbackNoiseEngine.reflectLoopbackIPv4Packet(packet)
    }

    // MARK: - A minimal client, enough to answer the question above

    private struct InitiationState {
        let senderIndex: Data
        let chainKey: Data
        let hash: Data
        let ephemeralPrivate: Data
    }

    /// The initiation plus the state needed to read the response, carried together
    /// so the probe cannot accidentally pair a packet with the wrong handshake.
    private struct Initiation {
        let packet: Data
        let state: InitiationState
    }

    private struct TransportKeys {
        let serverIndex: Data
        let clientIndex: Data
        let sendKey: Data
        let receiveKey: Data
    }

    private static let construction = Data("Noise_IKpsk2_25519_ChaChaPoly_BLAKE2s".utf8)
    private static let identifier = Data([
        0x57, 0x69, 0x72, 0x65, 0x47, 0x75, 0x61, 0x72, 0x64, 0x20, 0x76, 0x31, 0x20, 0x7A,
        0x78, 0x32, 0x63, 0x34, 0x20, 0x4A, 0x61, 0x73, 0x6F, 0x6E, 0x40, 0x7A, 0x78, 0x32,
        0x63, 0x34, 0x2E, 0x63, 0x6F, 0x6D,
    ])
    private static let mac1Label = Data("mac1----".utf8)
    private static let zeroPSK = Data(repeating: 0, count: 32)
    private static let clientIndex = Data([7, 7, 7, 7])

    private static func initiation(
        identity: LoopbackTunnelIdentity, clientSeed: Data, serverPublic: Data
    ) -> Initiation? {
        guard let ephemeral = try? Curve25519.KeyAgreement.PrivateKey() else { return nil }
        let ephemeralPublic = ephemeral.publicKey.rawRepresentation
        let chainingKey = LoopbackBlake2s.hash(construction)
        var chainKey = kdf(chainingKey, ephemeralPublic)[0]
        let initialHash = LoopbackBlake2s.hash(chainingKey + identifier)
        var hash = LoopbackBlake2s.hash(LoopbackBlake2s.hash(initialHash + serverPublic) + ephemeralPublic)
        guard let ephemeralDH = try? diffieHellman(ephemeral.rawRepresentation, serverPublic) else {
            return nil
        }
        let firstMix = kdf(chainKey, ephemeralDH, count: 2)
        chainKey = firstMix[0]
        guard
            let encryptedStatic = try? seal(
                firstMix[1], plaintext: identity.clientPublicKey, associatedData: hash)
        else { return nil }
        hash = LoopbackBlake2s.hash(hash + encryptedStatic)
        guard let staticDH = try? diffieHellman(clientSeed, serverPublic) else { return nil }
        let secondMix = kdf(chainKey, staticDH, count: 2)
        chainKey = secondMix[0]
        guard
            let encryptedTimestamp = try? seal(
                secondMix[1], plaintext: timestamp(), associatedData: hash)
        else { return nil }
        hash = LoopbackBlake2s.hash(hash + encryptedTimestamp)

        var packet = Data([1, 0, 0, 0])
        packet.append(clientIndex)
        packet.append(ephemeralPublic)
        packet.append(encryptedStatic)
        packet.append(encryptedTimestamp)
        let macKey = LoopbackBlake2s.hash(mac1Label + serverPublic)
        packet.append(LoopbackBlake2s.keyedMAC(macKey, message: packet, outputLength: 16))
        packet.append(Data(repeating: 0, count: 16))
        return Initiation(
            packet: packet,
            state: InitiationState(
                senderIndex: clientIndex,
                chainKey: chainKey,
                hash: hash,
                ephemeralPrivate: ephemeral.rawRepresentation))
    }

    private static func responseKeys(
        response: Data, initiationState state: InitiationState, identity: LoopbackTunnelIdentity,
        clientSeed: Data
    ) -> TransportKeys? {
        let bytes = [UInt8](response)
        guard bytes.count == 92, Data(bytes[8..<12]) == state.senderIndex else { return nil }
        let responderEphemeral = Data(bytes[12..<44])
        let firstMix = kdf(state.chainKey, responderEphemeral)
        let hash = LoopbackBlake2s.hash(state.hash + responderEphemeral)
        guard let ee = try? diffieHellman(state.ephemeralPrivate, responderEphemeral),
            let se = try? diffieHellman(clientSeed, responderEphemeral)
        else { return nil }
        var chainKey = kdf(firstMix[0], ee)[0]
        chainKey = kdf(chainKey, se)[0]
        let pskMix = kdf(chainKey, zeroPSK, count: 3)
        let updatedHash = LoopbackBlake2s.hash(hash + pskMix[1])
        guard let empty = try? open(pskMix[2], ciphertext: Data(bytes[44..<60]), associatedData: updatedHash),
            empty.isEmpty
        else { return nil }
        let transport = kdf(pskMix[0], Data(), count: 2)
        return TransportKeys(
            serverIndex: Data(bytes[4..<8]),
            clientIndex: state.senderIndex,
            sendKey: transport[0],
            receiveKey: transport[1])
    }

    private static func transportPacket(
        serverIndex: Data, sendKey: Data, counter: UInt64, packet: Data
    ) -> Data {
        let nonceData = Data(repeating: 0, count: 4) + counter.littleEndianBytes
        let box = try? ChaChaPoly.seal(
            packet,
            using: SymmetricKey(data: sendKey),
            nonce: ChaChaPoly.Nonce(data: nonceData),
            authenticating: Data())
        var transport = Data([4, 0, 0, 0])
        transport.append(serverIndex)
        transport.append(counter.littleEndianBytes)
        transport.append((box?.ciphertext ?? Data()) + (box?.tag ?? Data()))
        return transport
    }

    private static func openTransport(
        _ packet: Data, clientIndex: Data, receiveKey: Data
    ) -> Data? {
        let bytes = [UInt8](packet)
        guard bytes.count >= 32, Data(bytes[4..<8]) == clientIndex else { return nil }
        let counter = UInt64(littleEndianBytes: bytes[8..<16])
        return try? open(
            receiveKey, counter: counter, ciphertext: Data(bytes[16...]), associatedData: Data())
    }

    private static func ipv4Packet(to destination: String) -> Data? {
        let octets = destination.split(separator: ".").compactMap { UInt8($0) }
        guard octets.count == 4 else { return nil }
        var packet = Data(repeating: 0, count: 28)
        packet[0] = 0x45
        packet[2] = 0
        packet[3] = 28
        packet[9] = 17
        packet.replaceSubrange(12..<16, with: [10, 7, 0, 10])
        packet.replaceSubrange(16..<20, with: octets)
        return packet
    }

    // MARK: - Primitives

    private static func kdf(_ key: Data, _ input: Data, count: Int = 1) -> [Data] {
        let first = LoopbackBlake2s.hmac(key, message: input)
        var previous = Data()
        var result: [Data] = []
        for number in 1...count {
            previous = LoopbackBlake2s.hmac(first, message: previous + Data([UInt8(number)]))
            result.append(previous)
        }
        return result
    }

    private static func diffieHellman(_ privateKey: Data, _ publicKey: Data) throws -> Data {
        let secret = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: privateKey)
        let peer = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: publicKey)
        return try secret.sharedSecretFromKeyAgreement(with: peer).withUnsafeBytes { Data($0) }
    }

    private static func seal(
        _ key: Data, plaintext: Data, associatedData: Data
    ) throws -> Data {
        let nonce = try ChaChaPoly.Nonce(data: Data(repeating: 0, count: 12))
        let box = try ChaChaPoly.seal(
            plaintext, using: SymmetricKey(data: key), nonce: nonce, authenticating: associatedData)
        return box.ciphertext + box.tag
    }

    private static func open(
        _ key: Data, counter: UInt64 = 0, ciphertext: Data, associatedData: Data
    ) throws -> Data {
        let nonceData = Data(repeating: 0, count: 4) + counter.littleEndianBytes
        let box = try ChaChaPoly.SealedBox(
            nonce: ChaChaPoly.Nonce(data: nonceData),
            ciphertext: Data(ciphertext.dropLast(16)),
            tag: Data(ciphertext.suffix(16))
        )
        return try ChaChaPoly.open(box, using: SymmetricKey(data: key), authenticating: associatedData)
    }

    private static func timestamp() -> Data {
        let now = Date().timeIntervalSince1970
        let seconds = UInt64(now)
        var value = (0x4000_0000_0000_000A + seconds).bigEndian
        var result = withUnsafeBytes(of: &value) { Data($0) }
        var fraction = UInt32((now - Double(seconds)) * 1_000_000_000).bigEndian
        result.append(withUnsafeBytes(of: &fraction) { Data($0) })
        return result
    }
}
