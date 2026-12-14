// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation

/// AFC operations used by the classic Lockdown device transport.
public enum AFCPacketOperation: UInt64, Sendable {
    case status = 0x00000001
    case data = 0x00000002
    case readDirectory = 0x00000003
    case removePath = 0x00000008
    case makeDirectory = 0x00000009
    case fileOpen = 0x0000000D
    case fileOpenResponse = 0x0000000E
    case fileWrite = 0x00000010
    case fileSeek = 0x00000011
    case fileClose = 0x00000014
}

/// One decoded binary AFC packet.
public struct AFCPacket: Sendable, Equatable {
    public let packetNumber: UInt64
    public let operation: UInt64
    public let payload: Data

    public init(packetNumber: UInt64, operation: UInt64, payload: Data) {
        self.packetNumber = packetNumber
        self.operation = operation
        self.payload = payload
    }
}

/// Encodes and decodes AFC's 40-byte little-endian packet header.
public enum AFCPacketCodec {
    public static let headerLength = 40
    public static let magic = Data([0x43, 0x46, 0x41, 0x36, 0x4C, 0x50, 0x41, 0x41])
    public static let maximumPacketLength = 64 * 1_024 * 1_024

    public static func encode(_ packet: AFCPacket) throws -> Data {
        let totalLength = headerLength + packet.payload.count
        guard totalLength <= maximumPacketLength else {
            throw KagiError.invalidInput("AFC packet exceeds the 64 MiB transport limit.")
        }
        var data = magic
        appendLittleEndian(UInt64(totalLength), to: &data)
        appendLittleEndian(UInt64(totalLength), to: &data)
        appendLittleEndian(packet.packetNumber, to: &data)
        appendLittleEndian(packet.operation, to: &data)
        data.append(packet.payload)
        return data
    }

    public static func packetLength(inHeader header: Data) throws -> Int {
        guard header.count == headerLength,
              header.prefix(magic.count) == magic else {
            throw LockdownCodec.LockdownError.malformedMessage
        }
        let bytes = [UInt8](header)
        let entireLength = readLittleEndian(bytes, offset: 8)
        let thisLength = readLittleEndian(bytes, offset: 16)
        guard entireLength >= UInt64(headerLength),
              entireLength <= UInt64(maximumPacketLength),
              thisLength == entireLength else {
            throw LockdownCodec.LockdownError.malformedMessage
        }
        return Int(entireLength)
    }

    public static func decode(_ data: Data) throws -> AFCPacket {
        guard data.count >= headerLength,
              data.count <= maximumPacketLength,
              data.prefix(magic.count) == magic else {
            throw LockdownCodec.LockdownError.malformedMessage
        }
        let bytes = [UInt8](data)
        let entireLength = readLittleEndian(bytes, offset: 8)
        let thisLength = readLittleEndian(bytes, offset: 16)
        guard entireLength == UInt64(data.count),
              thisLength == entireLength else {
            throw LockdownCodec.LockdownError.malformedMessage
        }
        let payloadEnd = Int(thisLength)
        return AFCPacket(
            packetNumber: readLittleEndian(bytes, offset: 24),
            operation: readLittleEndian(bytes, offset: 32),
            payload: Data(bytes[headerLength..<payloadEnd])
        )
    }

    public static func nullTerminatedString(_ value: String) -> Data {
        var data = Data(value.utf8)
        data.append(0)
        return data
    }

    public static func littleEndian(_ value: UInt64) -> Data {
        var data = Data()
        appendLittleEndian(value, to: &data)
        return data
    }

    private static func appendLittleEndian(_ value: UInt64, to data: inout Data) {
        var littleEndian = value.littleEndian
        withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
    }

    private static func readLittleEndian(_ bytes: [UInt8], offset: Int) -> UInt64 {
        (0..<8).reduce(UInt64.zero) { partial, index in
            partial | (UInt64(bytes[offset + index]) << (index * 8))
        }
    }
}
