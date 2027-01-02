//
//  RemoteServiceDiscoveryHandshake.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import Foundation

/// Builds the versioned RemoteXPC device-handshake message used to request
/// the RSD service catalogue. The caller supplies a stable peer UUID; KagiStore
/// must not silently invent a new identity for every reconnect.
public enum RemoteServiceDiscoveryHandshake {
    public enum HandshakeError: Error, Equatable, Sendable {
        case invalidProtocolVersion
        case invalidVersionFlags
    }

    public static let defaultMessagingProtocolVersion: UInt64 = 7
    public static let defaultRemoteXPCVersionFlags: UInt64 = 0x0100_0000_0000_0006
    public static let alwaysSetAndDataFlags: UInt32 = 0x0000_0101

    public static func makeRequest(
        peerIdentifier: UUID,
        messagingProtocolVersion: UInt64 = defaultMessagingProtocolVersion,
        remoteXPCVersionFlags: UInt64 = defaultRemoteXPCVersionFlags,
        messageIdentifier: UInt64 = 1
    ) throws -> Data {
        guard (1...UInt64(UInt16.max)).contains(messagingProtocolVersion) else {
            throw HandshakeError.invalidProtocolVersion
        }
        guard remoteXPCVersionFlags != 0 else {
            throw HandshakeError.invalidVersionFlags
        }

        let request = RemoteXPCValue.dictionary([
            "MessageType": .string("Handshake"),
            "MessagingProtocolVersion": .uint64(messagingProtocolVersion),
            "UUID": .uuid(peerIdentifier),
            "Properties": .dictionary([
                "RemoteXPCVersionFlags": .uint64(remoteXPCVersionFlags),
                "SensitivePropertiesVisible": .bool(true),
            ]),
            "Services": .dictionary([:]),
        ])
        return try RemoteXPCObjectCodec.encodeMessage(
            request,
            flags: alwaysSetAndDataFlags,
            messageIdentifier: messageIdentifier)
    }
}
