//
//  RemoteXPCHTTP2ControlFrame.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import Foundation

/// Validated HTTP/2 SETTINGS values. Unknown setting identifiers are ignored
/// as required by RFC 7540; known settings with invalid values fail closed.
public struct RemoteXPCHTTP2Settings: Sendable, Equatable {
    public enum SettingsError: Error, Equatable, Sendable {
        case wrongFrameType
        case invalidStreamIdentifier
        case invalidFlags
        case invalidPayloadLength
        case invalidBooleanSetting
        case invalidInitialWindowSize
        case invalidMaximumFrameSize
        case invalidWindowUpdate
    }

    public var headerTableSize: UInt32?
    public var enablePush: Bool?
    public var maximumConcurrentStreams: UInt32?
    public var initialWindowSize: UInt32?
    public var maximumFrameSize: UInt32?
    public var maximumHeaderListSize: UInt32?

    public init() {}

    /// Parses one SETTINGS frame (type 0x4). ACK frames must have an empty
    /// payload. Each non-ACK setting is a six-byte identifier/value tuple.
    public static func decode(_ frame: RemoteXPCHTTP2Frame) throws -> Self? {
        guard frame.type == 0x4 else { throw SettingsError.wrongFrameType }
        guard frame.streamIdentifier == 0 else {
            throw SettingsError.invalidStreamIdentifier
        }
        guard frame.flags & 0xfe == 0 else { throw SettingsError.invalidFlags }
        let isAcknowledgement = frame.flags & 0x1 != 0
        if isAcknowledgement {
            guard frame.payload.isEmpty else { throw SettingsError.invalidPayloadLength }
            return nil
        }
        guard frame.payload.count.isMultiple(of: 6) else {
            throw SettingsError.invalidPayloadLength
        }

        var settings = Self()
        var offset = 0
        while offset < frame.payload.count {
            let identifier =
                (UInt16(frame.payload[offset]) << 8)
                | UInt16(frame.payload[offset + 1])
            let value =
                (UInt32(frame.payload[offset + 2]) << 24)
                | (UInt32(frame.payload[offset + 3]) << 16)
                | (UInt32(frame.payload[offset + 4]) << 8)
                | UInt32(frame.payload[offset + 5])
            switch identifier {
            case 0x1:
                settings.headerTableSize = value
            case 0x2:
                guard value <= 1 else { throw SettingsError.invalidBooleanSetting }
                settings.enablePush = value == 1
            case 0x3:
                settings.maximumConcurrentStreams = value
            case 0x4:
                guard value <= 0x7fff_ffff else {
                    throw SettingsError.invalidInitialWindowSize
                }
                settings.initialWindowSize = value
            case 0x5:
                guard (16_384...16_777_215).contains(value) else {
                    throw SettingsError.invalidMaximumFrameSize
                }
                settings.maximumFrameSize = value
            case 0x6:
                settings.maximumHeaderListSize = value
            default:
                break
            }
            offset += 6
        }
        return settings
    }
}

/// HTTP/2 WINDOW_UPDATE increment. A zero increment is a protocol error;
/// the reserved high bit is not part of the 31-bit increment.
public struct RemoteXPCHTTP2WindowUpdate: Sendable, Equatable {
    public enum UpdateError: Error, Equatable, Sendable {
        case wrongFrameType
        case invalidFlags
        case invalidPayloadLength
        case zeroIncrement
    }

    public let streamIdentifier: UInt32
    public let increment: UInt32

    public static func decode(_ frame: RemoteXPCHTTP2Frame) throws -> Self {
        guard frame.type == 0x8 else { throw UpdateError.wrongFrameType }
        guard frame.flags == 0 else { throw UpdateError.invalidFlags }
        guard frame.payload.count == 4 else { throw UpdateError.invalidPayloadLength }
        let raw =
            (UInt32(frame.payload[0]) << 24)
            | (UInt32(frame.payload[1]) << 16)
            | (UInt32(frame.payload[2]) << 8)
            | UInt32(frame.payload[3])
        let increment = raw & 0x7fff_ffff
        guard increment != 0 else { throw UpdateError.zeroIncrement }
        return Self(streamIdentifier: frame.streamIdentifier, increment: increment)
    }
}
