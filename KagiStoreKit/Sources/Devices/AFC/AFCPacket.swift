//
//  AFCPacket.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Why an AFC exchange could not be read or completed.
public enum AFCError: Error, Equatable, Sendable {
    /// The bytes are not an AFC packet, or the two length fields disagree.
    case malformedPacket
    /// The packet is larger than the transport will carry.
    case oversizePacket(Int)
    /// The connection ended in the middle of a packet.
    case connectionClosed
    /// The device answered a non-zero status for the operation.
    case deviceError(String)
    /// The lane was asked to do something the plan does not allow.
    case invalidPlan(String)

    public var description: String {
        switch self {
        case .malformedPacket: "The AFC packet is malformed."
        case .oversizePacket(let bytes): "An AFC packet of \(bytes) bytes exceeds the transport limit."
        case .connectionClosed: "The AFC connection closed mid-packet."
        case .deviceError(let message): message
        case .invalidPlan(let message): message
        }
    }
}

/// AFC operations used while writing a package to a device.
public enum AFCPacketOperation: UInt64, Sendable {
    case status = 0x0000_0001
    case data = 0x0000_0002
    case readDirectory = 0x0000_0003
    case getFileInfo = 0x0000_000A
    case removePath = 0x0000_0008
    case makeDirectory = 0x0000_0009
    case fileOpen = 0x0000_000D
    case fileOpenResponse = 0x0000_000E
    case fileRead = 0x0000_000F
    case fileWrite = 0x0000_0010
    case fileSeek = 0x0000_0011
    case fileClose = 0x0000_0014
    case renamePath = 0x0000_0018
}

/// One decoded AFC packet.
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

/// The AFC binary framing: a fixed header of `magic + entireLength + thisLength +
/// packetNumber + operation`, all little-endian, followed by the payload.
///
/// The device checks that the two length fields agree with the bytes it received,
/// which is why a stream that is merely "close enough" is refused rather than
/// repaired.
public enum AFCPacketCodec {
    public static let headerLength = 40
    public static let magic = Data([0x43, 0x46, 0x41, 0x36, 0x4C, 0x50, 0x41, 0x41])
    public static let maximumPacketLength = 64 * 1_024 * 1_024

    public static func encode(_ packet: AFCPacket) throws -> Data {
        let totalLength = headerLength + packet.payload.count
        guard totalLength <= maximumPacketLength else {
            throw AFCError.oversizePacket(totalLength)
        }
        var data = magic
        appendLittleEndian(UInt64(totalLength), to: &data)
        appendLittleEndian(UInt64(totalLength), to: &data)
        appendLittleEndian(packet.packetNumber, to: &data)
        appendLittleEndian(packet.operation, to: &data)
        data.append(packet.payload)
        return data
    }

    /// The length a header declares, so the caller knows how much more to read.
    public static func packetLength(inHeader header: Data) throws -> Int {
        guard header.count == headerLength, header.prefix(magic.count) == magic else {
            throw AFCError.malformedPacket
        }
        let bytes = [UInt8](header)
        let entireLength = readLittleEndian(bytes, offset: 8)
        let thisLength = readLittleEndian(bytes, offset: 16)
        guard entireLength >= UInt64(headerLength),
            entireLength <= UInt64(maximumPacketLength),
            thisLength == entireLength
        else { throw AFCError.malformedPacket }
        return Int(entireLength)
    }

    public static func decode(_ data: Data) throws -> AFCPacket {
        guard data.count >= headerLength,
            data.count <= maximumPacketLength,
            data.prefix(magic.count) == magic
        else { throw AFCError.malformedPacket }
        let bytes = [UInt8](data)
        let entireLength = readLittleEndian(bytes, offset: 8)
        let thisLength = readLittleEndian(bytes, offset: 16)
        guard entireLength == UInt64(data.count), thisLength == entireLength else {
            throw AFCError.malformedPacket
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

    /// A little-endian `UInt64` at the start of a payload, or `nil`.
    public static func uint64(in payload: Data) -> UInt64? {
        guard payload.count >= MemoryLayout<UInt64>.size else { return nil }
        return payload.prefix(8).withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) }
            .littleEndian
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
