//
//  RemotePairingFrame.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import CoreFoundation
import Foundation

/// A JSON value, kept as a value.
///
/// The pairing control channel carries envelopes whose shape varies by protocol
/// version and by message kind, including single-key wrappers (`{"_0": …}`). Decoding
/// into rigid structs would reject any field a newer firmware adds; keeping the tree
/// lets KagiStore read what it understands and preserve the rest untouched.
public indirect enum RemotePairingJSON: Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([RemotePairingJSON])
    case object([String: RemotePairingJSON])

    public init?(any value: Any) {
        if value is NSNull { self = .null; return }
        if let number = value as? NSNumber {
            // A JSON `true` arrives as a boolean CFNumber; an integer arrives as a
            // plain one. Casting both to `Bool` would turn 1 into "true".
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                self = .bool(number.boolValue)
            } else {
                self = .number(number.doubleValue)
            }
            return
        }
        if let text = value as? String { self = .string(text); return }
        if let list = value as? [Any] {
            var mapped: [RemotePairingJSON] = []
            for element in list {
                guard let converted = RemotePairingJSON(any: element) else { return nil }
                mapped.append(converted)
            }
            self = .array(mapped)
            return
        }
        if let dictionary = value as? [String: Any] {
            var mapped: [String: RemotePairingJSON] = [:]
            for (key, element) in dictionary {
                guard let converted = RemotePairingJSON(any: element) else { return nil }
                mapped[key] = converted
            }
            self = .object(mapped)
            return
        }
        return nil
    }

    public var objectValue: [String: RemotePairingJSON]? {
        if case .object(let object) = self { return object }
        return nil
    }

    public var stringValue: String? {
        if case .string(let text) = self { return text }
        return nil
    }

    public var numberValue: Double? {
        if case .number(let number) = self { return number }
        return nil
    }

    public var intValue: Int? {
        guard let number = numberValue, number.rounded() == number else { return nil }
        return Int(number)
    }

    public var boolValue: Bool? {
        if case .bool(let flag) = self { return flag }
        return nil
    }

    /// The value at a key path, or nothing.
    public func value(at path: [String]) -> RemotePairingJSON? {
        var current = self
        for key in path {
            guard let object = current.objectValue, let next = object[key] else { return nil }
            current = next
        }
        return current
    }

    /// The same tree as Foundation objects, for serialisation.
    public var foundationValue: Any {
        switch self {
        case .null: return NSNull()
        case .bool(let flag): return flag
        case .number(let number): return number
        case .string(let text): return text
        case .array(let list): return list.map(\.foundationValue)
        case .object(let object): return object.mapValues(\.foundationValue)
        }
    }
}

/// Why a control-channel frame could not be read.
public enum RemotePairingWireError: Error, Equatable, Sendable {
    case badMagic
    case emptyBody
    case malformedJSON(String)
    case missingField(String)
    case unexpectedOrigin(expected: String, actual: String)
    case unexpectedSequence(expected: UInt32, actual: UInt32)
    case malformedPairingData(String)
    case bufferLimitExceeded

    public var description: String {
        switch self {
        case .badMagic:
            return "The frame does not begin with the pairing control channel's marker."
        case .emptyBody:
            return "The frame carries no body."
        case .malformedJSON(let detail):
            return "The frame body is not readable JSON: \(detail)."
        case .missingField(let field):
            return "The frame is missing \(field)."
        case .unexpectedOrigin(let expected, let actual):
            return "The frame came from \(actual); \(expected) was expected."
        case .unexpectedSequence(let expected, let actual):
            return "The frame is numbered \(actual); \(expected) was expected."
        case .malformedPairingData(let detail):
            return "The pairing data could not be read: \(detail)."
        case .bufferLimitExceeded:
            return "The pairing stream exceeded its receive-buffer limit and was closed."
        }
    }
}

/// What a pairing-data message says, as far as this build reads it.
///
/// Only the TLV fields KagiStore needs are named. The state numbers are carried
/// through rather than interpreted, because the meanings belong to the protocol
/// version and inventing names for them would be inventing facts.
public struct RemotePairingPairingData: Equatable, Sendable {
    public static let stateType: UInt8 = 0x06
    public static let publicKeyType: UInt8 = 0x03
    public static let errorType: UInt8 = 0x07
    /// A Curve25519 public key is 32 bytes; anything else is not one.
    public static let publicKeyByteCount = 32

    public let state: UInt8
    public let publicKey: Data?
    public let errorCode: UInt8?

    public init(tlv bytes: [UInt8]) throws {
        let items: [TLV8.Item]
        do {
            items = try TLV8.decode(bytes)
        } catch {
            throw RemotePairingWireError.malformedPairingData("the TLV is not well formed")
        }
        guard let rawState = TLV8.value(of: Self.stateType, in: items), rawState.count == 1 else {
            throw RemotePairingWireError.malformedPairingData("no single-byte state")
        }
        state = rawState[0]
        if let key = TLV8.value(of: Self.publicKeyType, in: items) {
            guard key.count == Self.publicKeyByteCount else {
                throw RemotePairingWireError.malformedPairingData(
                    "the public key is \(key.count) bytes, not \(Self.publicKeyByteCount)")
            }
            publicKey = Data(key)
        } else {
            publicKey = nil
        }
        if let code = TLV8.value(of: Self.errorType, in: items) {
            guard code.count == 1 else {
                throw RemotePairingWireError.malformedPairingData("the error code is not one byte")
            }
            errorCode = code[0]
        } else {
            errorCode = nil
        }
    }
}

/// One envelope on the pairing control channel.
public struct RemotePairingEnvelope: Equatable, Sendable {
    public enum Origin: String, Equatable, Sendable {
        case host
        case device
    }

    /// The nine bytes every frame begins with.
    public static let marker = Data("RPPairing".utf8)
    /// Marker plus the two-byte big-endian body length.
    public static let headerByteCount = marker.count + 2
    /// A body length is two bytes on the wire, so this is the protocol's own ceiling.
    public static let maximumBodyByteCount = 65_535

    public let root: RemotePairingJSON
    /// The body exactly as it arrived, for callers that need to pass it on or log it.
    public let body: Data
    public let originatedBy: String
    public let sequenceNumber: UInt32

    public init(root: RemotePairingJSON, originatedBy: String, sequenceNumber: UInt32) throws {
        guard
            let encoded = try? JSONSerialization.data(
                withJSONObject: root.foundationValue, options: [.sortedKeys])
        else {
            throw RemotePairingWireError.malformedJSON("the envelope is not serialisable")
        }
        try self.init(body: encoded)
    }

    public init(body: Data) throws {
        guard !body.isEmpty else { throw RemotePairingWireError.emptyBody }
        guard body.count <= Self.maximumBodyByteCount else {
            throw RemotePairingWireError.malformedJSON("the body exceeds the frame limit")
        }
        let parsed: Any
        do {
            parsed = try JSONSerialization.jsonObject(with: body, options: [])
        } catch {
            throw RemotePairingWireError.malformedJSON("not JSON")
        }
        guard let root = RemotePairingJSON(any: parsed), let object = root.objectValue else {
            throw RemotePairingWireError.malformedJSON("the body is not an object")
        }
        guard let origin = object["originatedBy"]?.stringValue else {
            throw RemotePairingWireError.missingField("originatedBy")
        }
        guard let sequence = object["sequenceNumber"]?.intValue, sequence >= 0,
            sequence <= Int(UInt32.max)
        else {
            throw RemotePairingWireError.missingField("sequenceNumber")
        }
        self.root = root
        self.body = body
        self.originatedBy = origin
        self.sequenceNumber = UInt32(sequence)
    }

    public var origin: Origin? { Origin(rawValue: originatedBy) }

    /// The frame as bytes on the wire.
    public func frame() -> Data {
        var frame = Self.marker
        let length = UInt16(min(body.count, Self.maximumBodyByteCount))
        frame.append(UInt8(length >> 8))
        frame.append(UInt8(length & 0xff))
        frame.append(body)
        return frame
    }

    // MARK: - Reading particular messages

    /// The handshake block, wherever the wrapped envelope hides it.
    public var handshake: RemotePairingHandshake? {
        guard let block = Self.firstObject(under: "handshake", in: root, depth: 0),
            let inner = block["_0"]?.objectValue
        else { return nil }
        return RemotePairingHandshake(block: inner)
    }

    /// The pairing data carried by an event message, if this envelope carries any.
    public var pairingData: (kind: String, bytes: Data)? {
        guard let wrapper = Self.firstObject(under: "pairingData", in: root, depth: 0),
            let inner = wrapper["_0"]?.objectValue,
            let kind = inner["kind"]?.stringValue,
            let encoded = inner["data"]?.stringValue
        else { return nil }
        guard let bytes = Data(base64Encoded: encoded) else {
            return nil
        }
        return (kind, bytes)
    }

    /// Depth-limited search for the first object stored under `key`.
    ///
    /// The limit is not decoration: the body is remote input, and an unbounded walk of
    /// a deeply nested document is a cheap way to make the app spend a second on one
    /// frame.
    static func firstObject(
        under key: String, in value: RemotePairingJSON, depth: Int
    ) -> [String: RemotePairingJSON]? {
        guard depth < 12 else { return nil }
        switch value {
        case .object(let object):
            if let found = object[key]?.objectValue { return found }
            for (_, child) in object {
                if let found = firstObject(under: key, in: child, depth: depth + 1) {
                    return found
                }
            }
            return nil
        case .array(let list):
            for child in list {
                if let found = firstObject(under: key, in: child, depth: depth + 1) {
                    return found
                }
            }
            return nil
        default:
            return nil
        }
    }
}

/// The negotiated settings a handshake block reports, when it reports them.
public struct RemotePairingHandshake: Equatable, Sendable {
    public let wireProtocolVersion: Int?
    public let peerName: String?
    public let peerModel: String?
    public let allowsPairSetup: Bool?
    public let attemptPairVerify: Bool?

    public init(block: [String: RemotePairingJSON]) {
        wireProtocolVersion = block["wireProtocolVersion"]?.intValue
        let peer = block["peerDeviceInfo"]?.objectValue
        peerName = peer?["name"]?.stringValue
        peerModel = peer?["model"]?.stringValue
        let deviceOptions = block["deviceOptions"]?.objectValue
        allowsPairSetup = deviceOptions?["allowsPairSetup"]?.boolValue
        let hostOptions = block["hostOptions"]?.objectValue
        attemptPairVerify = hostOptions?["attemptPairVerify"]?.boolValue
    }
}

/// The outbound handshake, in the shape the control channel expects.
public enum RemotePairingHandshakeRequest {
    /// The protocol version a host announces. The device replies with the version it
    /// will speak; the two are not required to match.
    public static let announcedWireProtocolVersion = 19
    public static let method = "handshake"

    public static func envelope(
        attemptPairVerify: Bool = false,
        wireProtocolVersion: Int = announcedWireProtocolVersion,
        sequenceNumber: UInt32 = 0
    ) throws -> RemotePairingEnvelope {
        let call: RemotePairingJSON = .object([
            "_0": .object([
                method: .object([
                    "_0": .object([
                        "hostOptions": .object(["attemptPairVerify": .bool(attemptPairVerify)]),
                        "wireProtocolVersion": .number(Double(wireProtocolVersion)),
                    ])
                ])
            ])
        ])
        return try RemotePairingEnvelope(
            root: .object([
                "originatedBy": .string(RemotePairingEnvelope.Origin.host.rawValue),
                "request": call,
                "sequenceNumber": .number(Double(sequenceNumber)),
            ]),
            originatedBy: RemotePairingEnvelope.Origin.host.rawValue,
            sequenceNumber: sequenceNumber)
    }
}

/// Builds a host PairingData event. Pairing messages are events, not requests.
public enum RemotePairingPairingDataEvent {
    public static func envelope(
        data: Data,
        kind: String = "verifyManualPairing",
        startNewSession: Bool,
        sequenceNumber: UInt32
    ) throws -> RemotePairingEnvelope {
        let pairingData: RemotePairingJSON = .object([
            "_0": .object([
                "data": .string(data.base64EncodedString()),
                "kind": .string(kind),
                "startNewSession": .bool(startNewSession),
            ])
        ])
        let event: RemotePairingJSON = .object([
            "_0": .object(["pairingData": pairingData])
        ])
        return try RemotePairingEnvelope(
            root: .object([
                "originatedBy": .string(RemotePairingEnvelope.Origin.host.rawValue),
                "event": event,
                "sequenceNumber": .number(Double(sequenceNumber)),
            ]),
            originatedBy: RemotePairingEnvelope.Origin.host.rawValue,
            sequenceNumber: sequenceNumber)
    }
}

/// Reassembles frames from a byte stream.
///
/// A stream gives you fragments, not messages. This reads what is complete and keeps
/// the remainder, so a body split across reads is not mistaken for a short one.
public struct RemotePairingFrameDecoder: Sendable {
    /// Allows a small burst of coalesced frames while keeping a hard memory bound.
    public static let maximumBufferedByteCount =
        (RemotePairingEnvelope.maximumBodyByteCount + RemotePairingEnvelope.headerByteCount) * 4

    private var buffer = Data()
    private var isFailed = false

    public init() {}

    public var bufferedByteCount: Int { buffer.count }
    public var hasFailed: Bool { isFailed }

    /// Appends a stream fragment. Overflow poisons the decoder instead of
    /// truncating bytes and attempting to continue at an attacker-chosen offset.
    public mutating func append(_ data: Data) {
        guard !isFailed, !data.isEmpty else { return }
        guard data.count <= Self.maximumBufferedByteCount - buffer.count else {
            buffer.removeAll(keepingCapacity: false)
            isFailed = true
            return
        }
        buffer.append(data)
    }

    /// Discards any partial frame and explicitly starts a fresh stream.
    public mutating func reset() {
        buffer.removeAll(keepingCapacity: false)
        isFailed = false
    }

    /// The next complete frame, or nothing while the stream is still short.
    public mutating func next() throws -> RemotePairingEnvelope? {
        guard !isFailed else { throw RemotePairingWireError.bufferLimitExceeded }
        let marker = RemotePairingEnvelope.marker
        let comparable = min(buffer.count, marker.count)
        if comparable > 0 {
            let prefix = buffer.prefix(comparable)
            guard prefix == marker.prefix(comparable) else {
                throw RemotePairingWireError.badMagic
            }
        }
        guard buffer.count >= RemotePairingEnvelope.headerByteCount else { return nil }
        let lengthBytes = buffer.dropFirst(marker.count).prefix(2)
        let length =
            Int(lengthBytes[lengthBytes.startIndex]) << 8
            | Int(lengthBytes[lengthBytes.startIndex + 1])
        guard buffer.count >= RemotePairingEnvelope.headerByteCount + length else { return nil }
        let start = RemotePairingEnvelope.headerByteCount
        let body = Data(buffer.dropFirst(start).prefix(length))
        buffer.removeFirst(start + length)
        return try RemotePairingEnvelope(body: body)
    }
}

/// Checks that frames arrive from the peer we are talking to, in order, once each.
///
/// Sequence numbers are the only replay protection this channel has: a frame replayed
/// later would otherwise be indistinguishable from a fresh one.
public struct RemotePairingSequenceMonitor: Equatable, Sendable {
    public let peer: RemotePairingEnvelope.Origin
    public private(set) var lastAccepted: UInt32?

    public init(peer: RemotePairingEnvelope.Origin) {
        self.peer = peer
    }

    public mutating func accept(_ envelope: RemotePairingEnvelope) throws {
        guard envelope.originatedBy == peer.rawValue else {
            throw RemotePairingWireError.unexpectedOrigin(
                expected: peer.rawValue, actual: envelope.originatedBy)
        }
        let expected = lastAccepted.map { $0 &+ 1 } ?? 0
        guard envelope.sequenceNumber == expected else {
            throw RemotePairingWireError.unexpectedSequence(
                expected: expected, actual: envelope.sequenceNumber)
        }
        lastAccepted = envelope.sequenceNumber
    }
}

/// Raw-socket encrypted message envelope used after successful Pair-Verify.
/// Ciphertext is base64 encoded inside message.streamEncrypted._0.
public enum RemotePairingEncryptedMessage {
    public static func envelope(
        ciphertext: Data,
        origin: RemotePairingEnvelope.Origin,
        sequenceNumber: UInt32
    ) throws -> RemotePairingEnvelope {
        let message: RemotePairingJSON = .object([
            "streamEncrypted": .object([
                "_0": .string(ciphertext.base64EncodedString())
            ])
        ])
        return try RemotePairingEnvelope(
            root: .object([
                "message": message,
                "originatedBy": .string(origin.rawValue),
                "sequenceNumber": .number(Double(sequenceNumber)),
            ]),
            originatedBy: origin.rawValue,
            sequenceNumber: sequenceNumber)
    }

    /// Plaintext envelopes and malformed/non-canonical base64 are rejected.
    public static func ciphertext(from envelope: RemotePairingEnvelope) throws -> Data {
        guard
            let encoded = envelope.root.value(
                at: ["message", "streamEncrypted", "_0"])?.stringValue,
            let bytes = Data(base64Encoded: encoded),
            bytes.base64EncodedString() == encoded
        else {
            throw RemotePairingWireError.missingField("message.streamEncrypted._0")
        }
        return bytes
    }
}
