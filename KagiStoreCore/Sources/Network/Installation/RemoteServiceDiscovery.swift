// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Network

/// Values supported by the Remote Service Discovery control channel.
public indirect enum RemoteXPCValue: Sendable, Equatable {
    case null
    case boolean(Bool)
    case unsigned(UInt64)
    case signed(Int64)
    case string(String)
    case data(Data)
    case uuid(Data)
    case array([RemoteXPCValue])
    case dictionary([String: RemoteXPCValue])

    public var stringValue: String? {
        guard case .string(let value) = self else { return nil }
        return value
    }

    public var unsignedValue: UInt64? {
        guard case .unsigned(let value) = self else { return nil }
        return value
    }

    public var dictionaryValue: [String: RemoteXPCValue]? {
        guard case .dictionary(let value) = self else { return nil }
        return value
    }
}

/// Binary XPC payload codec used for service discovery metadata.
public enum RemoteXPCPayloadCodec {
    public static let maximumPayloadLength = 4 * 1_024 * 1_024
    private static let payloadMagic: UInt32 = 0x4213_3742

    public static func encode(_ value: RemoteXPCValue) throws -> Data {
        var result = Data()
        result.appendLittleEndian(payloadMagic)
        result.appendLittleEndian(UInt32(5))
        try append(value, to: &result, depth: 0)
        guard result.count <= maximumPayloadLength else { throw RemotePairingSessionError.frameTooLarge }
        return result
    }

    public static func decode(_ data: Data) throws -> RemoteXPCValue {
        guard data.count >= 8, data.count <= maximumPayloadLength,
              data.readLittleEndianUInt32(at: 0) == payloadMagic else {
            throw RemotePairingSessionError.invalidServiceResponse("Invalid XPC payload header.")
        }
        var reader = RemoteXPCPayloadReader(data: data, offset: 8)
        let value = try reader.read(depth: 0)
        guard reader.offset == data.count else {
            throw RemotePairingSessionError.invalidServiceResponse("Trailing bytes in XPC payload.")
        }
        return value
    }

    private static func append(_ value: RemoteXPCValue, to output: inout Data, depth: Int) throws {
        guard depth <= 32 else { throw RemotePairingSessionError.invalidServiceResponse("XPC nesting is too deep.") }
        switch value {
        case .null:
            output.appendLittleEndian(UInt32(0x1000))
        case .boolean(let value):
            output.appendLittleEndian(UInt32(0x2000))
            output.append(contentsOf: [value ? 1 : 0, 0, 0, 0])
        case .signed(let value):
            output.appendLittleEndian(UInt32(0x3000))
            output.appendLittleEndian(value)
        case .unsigned(let value):
            output.appendLittleEndian(UInt32(0x4000))
            output.appendLittleEndian(value)
        case .data(let value):
            output.appendLittleEndian(UInt32(0x8000))
            output.appendLength(value.count)
            output.append(value)
            output.padToFourBytes()
        case .string(let value):
            output.appendLittleEndian(UInt32(0x9000))
            let bytes = Data(value.utf8) + Data([0])
            output.appendLength(bytes.count)
            output.append(bytes)
            output.padToFourBytes()
        case .uuid(let value):
            guard value.count == 16 else { throw RemotePairingSessionError.invalidServiceResponse("Invalid UUID length.") }
            output.appendLittleEndian(UInt32(0xA000))
            output.append(value)
        case .array(let values):
            var body = Data()
            body.appendLength(values.count)
            for entry in values { try append(entry, to: &body, depth: depth + 1) }
            output.appendLittleEndian(UInt32(0xE000))
            output.appendLength(body.count)
            output.append(body)
        case .dictionary(let values):
            var body = Data()
            body.appendLength(values.count)
            for (key, entry) in values.sorted(by: { $0.key < $1.key }) {
                body.append(Data(key.utf8))
                body.append(0)
                body.padToFourBytes()
                try append(entry, to: &body, depth: depth + 1)
            }
            output.appendLittleEndian(UInt32(0xF000))
            output.appendLength(body.count)
            output.append(body)
        }
    }
}

public struct RemoteServiceCatalog: Sendable, Equatable {
    public let servicePorts: [String: UInt16]
    public let properties: [String: RemoteXPCValue]

    public init(servicePorts: [String: UInt16], properties: [String: RemoteXPCValue]) {
        self.servicePorts = servicePorts
        self.properties = properties
    }

    public func port(for service: String) throws -> UInt16 {
        guard let port = servicePorts[service] else {
            throw RemotePairingSessionError.invalidServiceResponse("The device did not advertise \(service).")
        }
        return port
    }
}

/// Opens independent RSD service channels and performs each channel's initial check-in.
public actor RemoteServiceDiscoveryClient {
    private let host: String
    private let port: UInt16
    private let hostIdentifier: UUID

    public init(host: String, port: UInt16, hostIdentifier: UUID = UUID()) {
        self.host = host
        self.port = port
        self.hostIdentifier = hostIdentifier
    }

    public func discoverServices() async throws -> RemoteServiceCatalog {
        let stream = RemotePairingWireConnection(host: host, port: port)
        try await stream.start(timeout: 12)
        do {
            try await stream.sendRaw(Data("PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n".utf8))
            try await stream.sendRaw(Self.http2Frame(type: 4, flags: 0, stream: 0, payload: Data([
                0, 3, 0, 0, 0, 100,
                0, 4, 0, 16, 0, 0
            ])))
            try await stream.sendRaw(Self.http2Frame(type: 8, flags: 0, stream: 0, payload: Data([0, 15, 0, 1])))
            try await stream.sendRaw(Self.http2Frame(type: 1, flags: 4, stream: 1, payload: Data()))
            try await stream.sendRaw(Self.http2Frame(type: 0, flags: 0, stream: 1, payload: Self.xpcWrapper(flags: 1, payload: try RemoteXPCPayloadCodec.encode(.dictionary([:])))))
            try await stream.sendRaw(Self.http2Frame(type: 1, flags: 4, stream: 3, payload: Data()))
            try await stream.sendRaw(Self.http2Frame(type: 0, flags: 0, stream: 3, payload: Self.xpcWrapper(flags: 0x0040_0001, payload: Data())))
            try await stream.sendRaw(Self.http2Frame(type: 0, flags: 0, stream: 1, payload: Self.xpcWrapper(flags: 0x0201, payload: Data())))

            let uuidBytes = Self.uuidBytes(hostIdentifier)
            let handshake: RemoteXPCValue = .dictionary([
                "MessageType": .string("Handshake"),
                "MessagingProtocolVersion": .unsigned(7),
                "UUID": .uuid(uuidBytes),
                "Properties": .dictionary([
                    "RemoteXPCVersionFlags": .unsigned(0x0100_0000_0000_0006),
                    "SensitivePropertiesVisible": .boolean(true)
                ]),
                "Services": .dictionary([:])
            ])
            try await sendXPCMessage(handshake, over: stream)
            let response = try await receiveXPCMessage(over: stream)
            guard let dictionary = response.dictionaryValue,
                  let rawServices = dictionary["Services"]?.dictionaryValue else {
                throw RemotePairingSessionError.invalidServiceResponse("The device returned no service catalog.")
            }
            var services: [String: UInt16] = [:]
            for (name, value) in rawServices {
                guard let fields = value.dictionaryValue,
                      let rawPort = fields["Port"]?.unsignedValue,
                      rawPort > 0, rawPort <= UInt64(UInt16.max) else { continue }
                services[name] = UInt16(rawPort)
            }
            guard !services.isEmpty else {
                throw RemotePairingSessionError.invalidServiceResponse("The device advertised no usable service ports.")
            }
            let catalog = RemoteServiceCatalog(
                servicePorts: services,
                properties: dictionary["Properties"]?.dictionaryValue ?? [:]
            )
            await stream.close()
            return catalog
        } catch {
            await stream.close()
            throw error
        }
    }

    public func openService(_ name: String, in catalog: RemoteServiceCatalog) async throws -> LockdownConnection {
        let servicePort = try catalog.port(for: name)
        let service = LockdownConnection(host: host, port: servicePort)
        try await service.start()
        do {
            try await service.send([
                "Label": "KagiStore",
                "ProtocolVersion": "2",
                "Request": "RSDCheckin"
            ])
            let checkin = try await service.receiveMessage()
            guard checkin["Request"] as? String == "RSDCheckin" else {
                throw RemotePairingSessionError.invalidServiceResponse("RSD service check-in was not acknowledged.")
            }
            let ready = try await service.receiveMessage()
            if let error = ready["Error"] as? String {
                throw RemotePairingSessionError.remoteRejected(error)
            }
            guard ready["Request"] as? String == "StartService" else {
                throw RemotePairingSessionError.invalidServiceResponse("RSD service startup did not complete.")
            }
            return service
        } catch {
            await service.close()
            throw error
        }
    }

    private func sendXPCMessage(_ value: RemoteXPCValue, over stream: RemotePairingWireConnection) async throws {
        let payload = try RemoteXPCPayloadCodec.encode(value)
        try await stream.sendRaw(Self.http2Frame(
            type: 0,
            flags: 0,
            stream: 1,
            payload: Self.xpcWrapper(flags: 0x0001_0101, payload: payload)
        ))
    }

    private func receiveXPCMessage(over stream: RemotePairingWireConnection) async throws -> RemoteXPCValue {
        var streamBuffers: [UInt32: Data] = [:]
        while true {
            let header = try await stream.receiveRaw(count: 9, timeout: 12)
            let bytes = [UInt8](header)
            let length = Int(bytes[0]) << 16 | Int(bytes[1]) << 8 | Int(bytes[2])
            let type = bytes[3]
            let flags = bytes[4]
            let rawStream = UInt32(bytes[5]) << 24 | UInt32(bytes[6]) << 16 | UInt32(bytes[7]) << 8 | UInt32(bytes[8])
            let streamID = rawStream & 0x7fff_ffff
            guard length <= 1_048_576 else { throw RemotePairingSessionError.invalidServiceResponse("HTTP/2 frame is oversized.") }
            let payload = try await stream.receiveRaw(count: length, timeout: 12)
            switch type {
            case 0:
                var collected = streamBuffers[streamID, default: Data()]
                collected.append(payload)
                streamBuffers[streamID] = collected
                if let message = try Self.consumeXPCMessage(from: &collected) {
                    streamBuffers[streamID] = collected
                    if case .dictionary(let dictionary) = message, dictionary.isEmpty { continue }
                    return message
                }
                streamBuffers[streamID] = collected
            case 4 where flags & 1 == 0:
                try await stream.sendRaw(Self.http2Frame(type: 4, flags: 1, stream: 0, payload: Data()))
            case 6 where flags & 1 == 0:
                try await stream.sendRaw(Self.http2Frame(type: 6, flags: 1, stream: 0, payload: payload))
            case 7:
                throw RemotePairingSessionError.invalidServiceResponse("The device closed service discovery.")
            case 3:
                throw RemotePairingSessionError.invalidServiceResponse("The device reset the discovery stream.")
            case 8:
                continue
            default:
                continue
            }
        }
    }

    private static func consumeXPCMessage(from data: inout Data) throws -> RemoteXPCValue? {
        guard data.count >= 24 else { return nil }
        guard data.readLittleEndianUInt32(at: 0) == 0x29b0_0b92 else {
            throw RemotePairingSessionError.invalidServiceResponse("Invalid XPC message wrapper.")
        }
        guard let length = data.readLittleEndianUInt64(at: 8),
              length <= UInt64(RemoteXPCPayloadCodec.maximumPayloadLength) else {
            throw RemotePairingSessionError.frameTooLarge
        }
        let fullLength = 24 + Int(length)
        guard data.count >= fullLength else { return nil }
        let payload = Data(data[24..<fullLength])
        data.removeSubrange(0..<fullLength)
        guard !payload.isEmpty else { return .dictionary([:]) }
        return try RemoteXPCPayloadCodec.decode(payload)
    }

    private static func xpcWrapper(flags: UInt32, payload: Data) -> Data {
        var data = Data()
        data.appendLittleEndian(UInt32(0x29b0_0b92))
        data.appendLittleEndian(flags)
        data.appendLittleEndian(UInt64(payload.count))
        data.appendLittleEndian(UInt64(1))
        data.append(payload)
        return data
    }

    private static func http2Frame(type: UInt8, flags: UInt8, stream: UInt32, payload: Data) -> Data {
        let length = payload.count
        var frame = Data([
            UInt8((length >> 16) & 0xff), UInt8((length >> 8) & 0xff), UInt8(length & 0xff), type, flags,
            UInt8((stream >> 24) & 0x7f), UInt8((stream >> 16) & 0xff),
            UInt8((stream >> 8) & 0xff), UInt8(stream & 0xff)
        ])
        frame.append(payload)
        return frame
    }

    private static func uuidBytes(_ uuid: UUID) -> Data {
        var value = uuid.uuid
        return withUnsafeBytes(of: &value) { Data($0) }
    }
}

private struct RemoteXPCPayloadReader {
    let data: Data
    var offset: Int

    mutating func read(depth: Int) throws -> RemoteXPCValue {
        guard depth <= 32, let tag = data.readLittleEndianUInt32(at: offset) else {
            throw RemotePairingSessionError.invalidServiceResponse("Truncated XPC value.")
        }
        offset += 4
        switch tag {
        case 0x1000:
            return .null
        case 0x2000:
            let raw = try take(4)
            return .boolean(raw[0] != 0)
        case 0x3000:
            guard let value = data.readLittleEndianInt64(at: offset) else { throw invalidValue() }
            offset += 8
            return .signed(value)
        case 0x4000:
            guard let value = data.readLittleEndianUInt64(at: offset) else { throw invalidValue() }
            offset += 8
            return .unsigned(value)
        case 0x8000:
            let raw = try readLengthPrefixed()
            return .data(raw)
        case 0x9000:
            let raw = try readLengthPrefixed()
            guard let terminator = raw.firstIndex(of: 0), let value = String(data: raw[..<terminator], encoding: .utf8) else {
                throw invalidValue()
            }
            return .string(value)
        case 0xA000:
            return .uuid(try take(16))
        case 0xE000:
            let bodyLength = try readLength()
            let end = offset + bodyLength
            guard end <= data.count, let count = data.readLittleEndianUInt32(at: offset) else { throw invalidValue() }
            offset += 4
            guard count <= 65_536 else { throw invalidValue() }
            var items: [RemoteXPCValue] = []
            for _ in 0..<count { items.append(try read(depth: depth + 1)) }
            guard offset == end else { throw invalidValue() }
            return .array(items)
        case 0xF000:
            let bodyLength = try readLength()
            let end = offset + bodyLength
            guard end <= data.count, let count = data.readLittleEndianUInt32(at: offset) else { throw invalidValue() }
            offset += 4
            guard count <= 65_536 else { throw invalidValue() }
            var values: [String: RemoteXPCValue] = [:]
            for _ in 0..<count {
                guard let keyEnd = data[offset...].firstIndex(of: 0),
                      let key = String(data: data[offset..<keyEnd], encoding: .utf8) else { throw invalidValue() }
                offset = keyEnd + 1
                alignToFourBytes()
                values[key] = try read(depth: depth + 1)
            }
            guard offset == end else { throw invalidValue() }
            return .dictionary(values)
        default:
            throw RemotePairingSessionError.invalidServiceResponse("Unsupported XPC type 0x\(String(tag, radix: 16)).")
        }
    }

    private mutating func readLengthPrefixed() throws -> Data {
        let length = try readLength()
        let bytes = try take(length)
        alignToFourBytes()
        return bytes
    }

    private mutating func readLength() throws -> Int {
        guard let length = data.readLittleEndianUInt32(at: offset), length <= UInt32(RemoteXPCPayloadCodec.maximumPayloadLength) else {
            throw invalidValue()
        }
        offset += 4
        return Int(length)
    }

    private mutating func take(_ length: Int) throws -> Data {
        guard length >= 0, offset <= data.count, length <= data.count - offset else { throw invalidValue() }
        let value = Data(data[offset..<(offset + length)])
        offset += length
        return value
    }

    private mutating func alignToFourBytes() {
        offset = (offset + 3) & ~3
    }

    private func invalidValue() -> RemotePairingSessionError {
        .invalidServiceResponse("Malformed XPC value payload.")
    }
}

private extension Data {
    mutating func appendLength(_ value: Int) {
        appendLittleEndian(UInt32(value))
    }

    mutating func padToFourBytes() {
        let count = (4 - (count % 4)) % 4
        append(Data(repeating: 0, count: count))
    }

    mutating func appendLittleEndian<T: FixedWidthInteger>(_ value: T) {
        var value = value.littleEndian
        Swift.withUnsafeBytes(of: &value) { append(contentsOf: $0) }
    }

    func readLittleEndianUInt32(at offset: Int) -> UInt32? {
        guard offset >= 0, offset <= count, count - offset >= 4 else { return nil }
        return UInt32(self[offset]) | UInt32(self[offset + 1]) << 8
            | UInt32(self[offset + 2]) << 16 | UInt32(self[offset + 3]) << 24
    }

    func readLittleEndianUInt64(at offset: Int) -> UInt64? {
        guard offset >= 0, offset <= count, count - offset >= 8 else { return nil }
        var result: UInt64 = 0
        for index in 0..<8 { result |= UInt64(self[offset + index]) << (index * 8) }
        return result
    }

    func readLittleEndianInt64(at offset: Int) -> Int64? {
        readLittleEndianUInt64(at: offset).map(Int64.init(bitPattern:))
    }
}
