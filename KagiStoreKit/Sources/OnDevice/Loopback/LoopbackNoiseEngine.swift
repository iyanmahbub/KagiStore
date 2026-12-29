//
//  LoopbackNoiseEngine.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import CryptoKit
import Foundation
import Security

/// A `Noise_IKpsk2_25519_ChaChaPoly_BLAKE2s` responder for the loopback peer.
///
/// The tunnel client authenticates against this side's static key and proves it
/// holds the paired static key; only then are transport packets opened and the
/// IPv4 payload reflected back to the same device. The psk slot is the
/// construction's, and is zero here because this peer is not paired out of band.
///
/// Replay protection is per-session and windowed, and the handshake timestamp is
/// required to advance, so a captured initiation cannot be replayed into a new
/// session.
struct LoopbackNoiseEngine {
    private static let construction = Data("Noise_IKpsk2_25519_ChaChaPoly_BLAKE2s".utf8)
    private static let identifier = Data([
        0x57, 0x69, 0x72, 0x65, 0x47, 0x75, 0x61, 0x72, 0x64, 0x20, 0x76, 0x31, 0x20, 0x7A,
        0x78, 0x32, 0x63, 0x34, 0x20, 0x4A, 0x61, 0x73, 0x6F, 0x6E, 0x40, 0x7A, 0x78, 0x32,
        0x63, 0x34, 0x2E, 0x63, 0x6F, 0x6D,
    ])
    private static let mac1Label = Data("mac1----".utf8)
    private static let tai64Base: UInt64 = 0x4000_0000_0000_000A
    private static let initiation: UInt8 = 1
    private static let response: UInt8 = 2
    private static let transport: UInt8 = 4
    private static let zeroPSK = Data(repeating: 0, count: 32)
    /// The one address reflected back to this device.
    private static let loopbackAddress: [UInt8] =
        LoopbackTunnel.targetAddress.split(separator: ".").compactMap { UInt8($0) }
    private static let sessionLifetime: TimeInterval = 300

    private struct Session {
        let peerIndex: Data
        let sendKey: Data
        let receiveKey: Data
        var sendCounter: UInt64 = 0
        var highestReceivedCounter: UInt64?
        var receivedReplayWindow: UInt64 = 0
        var createdAt = Date()

        mutating func recordReceivedCounter(_ counter: UInt64) -> Bool {
            if let highestReceivedCounter {
                if counter > highestReceivedCounter {
                    let advance = counter - highestReceivedCounter
                    receivedReplayWindow = advance >= 64 ? 1 : (receivedReplayWindow << advance) | 1
                    self.highestReceivedCounter = counter
                    return true
                }
                let behind = highestReceivedCounter - counter
                guard behind < 64 else { return false }
                let mask = UInt64(1) << behind
                guard receivedReplayWindow & mask == 0 else { return false }
                receivedReplayWindow |= mask
                return true
            }
            highestReceivedCounter = counter
            receivedReplayWindow = 1
            return true
        }
    }

    private struct PendingHandshake {
        let senderIndex: Data
        let chainKey: Data
        let hash: Data
        let ephemeralPrivateKey: Data
        let createdAt: Date
    }

    private let serverPrivateKey: Data
    private let clientPublicKey: Data
    private let serverPublicKey: Data
    private let staticDH: Data
    private let mac1IncomingKey: Data
    private let mac1OutgoingKey: Data
    private let responderInitialHash: Data
    private var sessions: [Data: Session] = [:]
    private var pendingHandshake: PendingHandshake?
    private var lastTimestamp = Data(repeating: 0, count: 12)

    init(identity: LoopbackTunnelIdentity) throws {
        serverPrivateKey = identity.serverPrivateKey
        clientPublicKey = identity.clientPublicKey
        serverPublicKey = identity.serverPublicKey
        staticDH = try Self.diffieHellman(
            privateKey: identity.serverPrivateKey, publicKey: identity.clientPublicKey)
        mac1IncomingKey = Self.hash(Self.mac1Label + identity.serverPublicKey)
        mac1OutgoingKey = Self.hash(Self.mac1Label + identity.clientPublicKey)
        responderInitialHash = Self.hash(Self.initialHash + identity.serverPublicKey)
    }

    /// The reply a datagram earns, or `nil` when it is refused.
    mutating func handle(_ packet: Data) -> Data? {
        let bytes = [UInt8](packet)
        guard bytes.count >= 4, bytes[1] == 0, bytes[2] == 0, bytes[3] == 0 else { return nil }
        switch bytes[0] {
        case Self.initiation where bytes.count == 148:
            return handleInitiation(packet)
        case Self.response where bytes.count == 92:
            return handleResponse(packet)
        case Self.transport where bytes.count >= 32:
            return handleTransport(packet)
        default:
            return nil
        }
    }

    private static let initialHash = hash(hash(construction) + identifier)

    private mutating func handleInitiation(_ packet: Data) -> Data? {
        let bytes = [UInt8](packet)
        guard
            Self.keyedMAC(mac1IncomingKey, message: Data(bytes[0..<116]), outputLength: 16)
                .constantTimeEquals(Data(bytes[116..<132]))
        else { return nil }
        let senderIndex = Data(bytes[4..<8])
        let initiatorEphemeral = Data(bytes[8..<40])
        var chainKey = Self.kdf(Self.hash(Self.construction), initiatorEphemeral, count: 1)[0]
        var hash = Self.hash(responderInitialHash + initiatorEphemeral)
        guard
            let ephemeralDH = try? Self.diffieHellman(
                privateKey: serverPrivateKey,
                publicKey: initiatorEphemeral
            )
        else { return nil }
        let firstMix = Self.kdf(chainKey, ephemeralDH, count: 2)
        chainKey = firstMix[0]
        guard
            let initiatorStatic = Self.open(
                firstMix[1], ciphertext: Data(bytes[40..<88]), associatedData: hash),
            initiatorStatic == clientPublicKey
        else { return nil }
        hash = Self.hash(hash + Data(bytes[40..<88]))
        let staticMix = Self.kdf(chainKey, staticDH, count: 2)
        chainKey = staticMix[0]
        guard
            let timestamp = Self.open(staticMix[1], ciphertext: Data(bytes[88..<116]), associatedData: hash),
            timestamp.count == 12,
            timestamp != lastTimestamp,
            lastTimestamp.lexicographicallyPrecedes(timestamp)
        else { return nil }
        hash = Self.hash(hash + Data(bytes[88..<116]))
        lastTimestamp = timestamp

        let responderEphemeral = Curve25519.KeyAgreement.PrivateKey()
        let ephemeralPublic = responderEphemeral.publicKey.rawRepresentation
        chainKey = Self.kdf(chainKey, ephemeralPublic, count: 1)[0]
        hash = Self.hash(hash + ephemeralPublic)
        guard
            let ee = try? Self.diffieHellman(
                privateKey: responderEphemeral.rawRepresentation,
                publicKey: initiatorEphemeral
            ),
            let es = try? Self.diffieHellman(
                privateKey: responderEphemeral.rawRepresentation,
                publicKey: initiatorStatic
            )
        else { return nil }
        chainKey = Self.kdf(chainKey, ee, count: 1)[0]
        chainKey = Self.kdf(chainKey, es, count: 1)[0]
        let pskMix = Self.kdf(chainKey, Self.zeroPSK, count: 3)
        chainKey = pskMix[0]
        hash = Self.hash(hash + pskMix[1])
        guard let emptyTag = Self.seal(pskMix[2], plaintext: Data(), associatedData: hash) else {
            return nil
        }

        guard let receiverIndex = Self.randomBytes(count: 4) else { return nil }
        var reply = Data([Self.response, 0, 0, 0])
        reply.append(receiverIndex)
        reply.append(senderIndex)
        reply.append(ephemeralPublic)
        reply.append(emptyTag)
        let transportKeys = Self.kdf(chainKey, Data(), count: 2)
        sessions[receiverIndex] = Session(
            peerIndex: senderIndex,
            sendKey: transportKeys[1],
            receiveKey: transportKeys[0]
        )
        pruneSessions()
        return Self.appendMACs(to: reply, key: mac1OutgoingKey)
    }

    private mutating func handleTransport(_ packet: Data) -> Data? {
        let bytes = [UInt8](packet)
        let receiverIndex = Data(bytes[4..<8])
        guard var session = sessions[receiverIndex] else { return initiateHandshakeIfDue() }
        let counter = UInt64(littleEndianBytes: bytes[8..<16])
        guard
            let clear = Self.open(
                session.receiveKey,
                nonceCounter: counter,
                ciphertext: Data(bytes[16...]),
                associatedData: Data()
            ),
            session.recordReceivedCounter(counter)
        else { return nil }
        guard let reflected = Self.reflectLoopbackIPv4Packet(clear) else {
            sessions[receiverIndex] = session
            return nil
        }
        session.sendCounter &+= 1
        var reply = Data([Self.transport, 0, 0, 0])
        reply.append(session.peerIndex)
        let outboundCounter = session.sendCounter - 1
        reply.append(outboundCounter.littleEndianBytes)
        guard
            let ciphertext = Self.seal(
                session.sendKey,
                nonceCounter: outboundCounter,
                plaintext: reflected,
                associatedData: Data()
            )
        else { return nil }
        reply.append(ciphertext)
        sessions[receiverIndex] = session
        pruneSessions()
        return reply
    }

    private mutating func initiateHandshakeIfDue() -> Data? {
        if let pendingHandshake, Date().timeIntervalSince(pendingHandshake.createdAt) < 2 {
            return nil
        }
        let ephemeral = Curve25519.KeyAgreement.PrivateKey()
        guard let senderIndex = Self.randomBytes(count: 4) else { return nil }
        let ephemeralPrivate = ephemeral.rawRepresentation
        let ephemeralPublic = ephemeral.publicKey.rawRepresentation
        var chainKey = Self.kdf(Self.hash(Self.construction), ephemeralPublic, count: 1)[0]
        var hash = Self.hash(Self.hash(Self.initialHash + clientPublicKey) + ephemeralPublic)
        guard
            let ephemeralStaticDH = try? Self.diffieHellman(
                privateKey: ephemeralPrivate,
                publicKey: clientPublicKey
            )
        else { return nil }
        let firstMix = Self.kdf(chainKey, ephemeralStaticDH, count: 2)
        chainKey = firstMix[0]
        guard
            let encryptedStatic = Self.seal(
                firstMix[1], plaintext: serverPublicKey, associatedData: hash)
        else { return nil }
        hash = Self.hash(hash + encryptedStatic)
        let secondMix = Self.kdf(chainKey, staticDH, count: 2)
        chainKey = secondMix[0]
        let timestamp = Self.timestamp()
        guard
            let encryptedTimestamp = Self.seal(
                secondMix[1], plaintext: timestamp, associatedData: hash)
        else { return nil }
        hash = Self.hash(hash + encryptedTimestamp)

        var initiation = Data([Self.initiation, 0, 0, 0])
        initiation.append(senderIndex)
        initiation.append(ephemeralPublic)
        initiation.append(encryptedStatic)
        initiation.append(encryptedTimestamp)
        pendingHandshake = PendingHandshake(
            senderIndex: senderIndex,
            chainKey: chainKey,
            hash: hash,
            ephemeralPrivateKey: ephemeralPrivate,
            createdAt: Date()
        )
        return Self.appendMACs(to: initiation, key: mac1OutgoingKey)
    }

    private mutating func handleResponse(_ packet: Data) -> Data? {
        let bytes = [UInt8](packet)
        guard let pendingHandshake,
            Data(bytes[8..<12]) == pendingHandshake.senderIndex,
            Self.keyedMAC(mac1IncomingKey, message: Data(bytes[0..<60]), outputLength: 16)
                .constantTimeEquals(Data(bytes[60..<76]))
        else { return nil }
        let responderEphemeral = Data(bytes[12..<44])
        let firstMix = Self.kdf(pendingHandshake.chainKey, responderEphemeral, count: 1)
        var hash = Self.hash(pendingHandshake.hash + responderEphemeral)
        guard
            let ee = try? Self.diffieHellman(
                privateKey: pendingHandshake.ephemeralPrivateKey,
                publicKey: responderEphemeral
            ),
            let se = try? Self.diffieHellman(
                privateKey: serverPrivateKey,
                publicKey: responderEphemeral
            )
        else { return nil }
        var chainKey = Self.kdf(firstMix[0], ee, count: 1)[0]
        chainKey = Self.kdf(chainKey, se, count: 1)[0]
        let pskMix = Self.kdf(chainKey, Self.zeroPSK, count: 3)
        chainKey = pskMix[0]
        hash = Self.hash(hash + pskMix[1])
        guard
            let emptyTag = Self.open(pskMix[2], ciphertext: Data(bytes[44..<60]), associatedData: hash),
            emptyTag.isEmpty
        else { return nil }
        let transportKeys = Self.kdf(chainKey, Data(), count: 2)
        let peerIndex = Data(bytes[4..<8])
        var session = Session(
            peerIndex: peerIndex,
            sendKey: transportKeys[0],
            receiveKey: transportKeys[1]
        )
        let keepalive = Self.makeTransportPacket(session: &session, plaintext: Data())
        sessions[pendingHandshake.senderIndex] = session
        self.pendingHandshake = nil
        pruneSessions()
        return keepalive
    }

    private static func makeTransportPacket(session: inout Session, plaintext: Data) -> Data? {
        let counter = session.sendCounter
        guard
            let ciphertext = seal(
                session.sendKey,
                nonceCounter: counter,
                plaintext: plaintext,
                associatedData: Data()
            )
        else { return nil }
        session.sendCounter &+= 1
        var packet = Data([transport, 0, 0, 0])
        packet.append(session.peerIndex)
        packet.append(counter.littleEndianBytes)
        packet.append(ciphertext)
        return packet
    }

    private static func timestamp() -> Data {
        let now = Date().timeIntervalSince1970
        let seconds = UInt64(now)
        let nanoseconds = UInt32((now - Double(seconds)) * 1_000_000_000)
        var bytes = (Self.tai64Base + seconds).bigEndianBytes
        bytes.append(nanoseconds.bigEndianBytes)
        return bytes
    }

    private mutating func pruneSessions() {
        let cutoff = Date().addingTimeInterval(-Self.sessionLifetime)
        sessions = sessions.filter { $0.value.createdAt >= cutoff }
        if sessions.count > 16 {
            let oldest = sessions.sorted { $0.value.createdAt < $1.value.createdAt }
            for (index, _) in oldest.prefix(sessions.count - 16) {
                sessions.removeValue(forKey: index)
            }
        }
    }

    /// Swaps the source and destination of a packet addressed to this device.
    ///
    /// Only packets whose destination is exactly the loopback address are
    /// reflected; anything else would turn the responder into a router.
    static func reflectLoopbackIPv4Packet(_ packet: Data) -> Data? {
        var bytes = [UInt8](packet)
        guard bytes.count >= 20, bytes[0] >> 4 == 4 else { return nil }
        let headerLength = Int(bytes[0] & 0x0F) * 4
        let packetLength = Int(bytes[2]) << 8 | Int(bytes[3])
        guard headerLength >= 20, packetLength >= headerLength, packetLength <= bytes.count,
            Array(bytes[16..<20]) == loopbackAddress
        else { return nil }
        for offset in 0..<4 {
            let source = bytes[12 + offset]
            bytes[12 + offset] = bytes[16 + offset]
            bytes[16 + offset] = source
        }
        return Data(bytes)
    }

    private static func appendMACs(to message: Data, key: Data) -> Data {
        var packet = message
        packet.append(keyedMAC(key, message: message, outputLength: 16))
        packet.append(Data(repeating: 0, count: 16))
        return packet
    }

    private static func hash(_ data: Data) -> Data { LoopbackBlake2s.hash(data) }

    private static func keyedMAC(_ key: Data, message: Data, outputLength: Int) -> Data {
        LoopbackBlake2s.keyedMAC(key, message: message, outputLength: outputLength)
    }

    private static func kdf(_ key: Data, _ input: Data, count: Int) -> [Data] {
        let first = LoopbackBlake2s.hmac(key, message: input)
        var results: [Data] = []
        var previous = Data()
        for index in 1...count {
            var input = previous
            input.append(UInt8(index))
            previous = LoopbackBlake2s.hmac(first, message: input)
            results.append(previous)
        }
        return results
    }

    private static func diffieHellman(privateKey: Data, publicKey: Data) throws -> Data {
        let privateKey = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: privateKey)
        let publicKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: publicKey)
        let shared = try privateKey.sharedSecretFromKeyAgreement(with: publicKey)
        return shared.withUnsafeBytes { Data($0) }
    }

    private static func seal(
        _ keyData: Data,
        nonceCounter: UInt64 = 0,
        plaintext: Data,
        associatedData: Data
    ) -> Data? {
        guard keyData.count == 32,
            let nonce = try? ChaChaPoly.Nonce(data: nonceBytes(nonceCounter))
        else { return nil }
        let key = SymmetricKey(data: keyData)
        guard
            let box = try? ChaChaPoly.seal(
                plaintext,
                using: key,
                nonce: nonce,
                authenticating: associatedData
            )
        else { return nil }
        return box.ciphertext + box.tag
    }

    private static func open(
        _ keyData: Data,
        nonceCounter: UInt64 = 0,
        ciphertext: Data,
        associatedData: Data
    ) -> Data? {
        guard ciphertext.count >= 16, keyData.count == 32,
            let nonce = try? ChaChaPoly.Nonce(data: nonceBytes(nonceCounter))
        else { return nil }
        let key = SymmetricKey(data: keyData)
        let sealed = Data(ciphertext.dropLast(16))
        let tag = Data(ciphertext.suffix(16))
        guard let box = try? ChaChaPoly.SealedBox(nonce: nonce, ciphertext: sealed, tag: tag) else {
            return nil
        }
        return try? ChaChaPoly.open(box, using: key, authenticating: associatedData)
    }

    private static func nonceBytes(_ counter: UInt64) -> Data {
        Data(repeating: 0, count: 4) + counter.littleEndianBytes
    }

    private static func randomBytes(count: Int) -> Data? {
        var bytes = Data(count: count)
        let status = bytes.withUnsafeMutableBytes { buffer in
            SecRandomCopyBytes(kSecRandomDefault, count, buffer.baseAddress!)
        }
        return status == errSecSuccess ? bytes : nil
    }
}

extension Data {
    /// Equality that does not stop early, for MAC comparison.
    func constantTimeEquals(_ other: Data) -> Bool {
        guard count == other.count else { return false }
        var difference: UInt8 = 0
        for (left, right) in zip(self, other) { difference |= left ^ right }
        return difference == 0
    }
}

extension UInt64 {
    var littleEndianBytes: Data {
        var value = littleEndian
        return withUnsafeBytes(of: &value) { Data($0) }
    }

    var bigEndianBytes: Data {
        var value = bigEndian
        return withUnsafeBytes(of: &value) { Data($0) }
    }

    init(littleEndianBytes: ArraySlice<UInt8>) {
        var value: UInt64 = 0
        for (offset, byte) in littleEndianBytes.enumerated() {
            value |= UInt64(byte) << (offset * 8)
        }
        self = value
    }
}

extension UInt32 {
    var bigEndianBytes: Data {
        var value = bigEndian
        return withUnsafeBytes(of: &value) { Data($0) }
    }
}
