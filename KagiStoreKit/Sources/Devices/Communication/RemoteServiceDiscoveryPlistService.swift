//
//  RemoteServiceDiscoveryPlistService.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import Foundation

/// Bounded length-prefixed XML-plist service transport for lockdown-style
/// services opened through RSDCheckin. Request/response ordering is serialized
/// by each workflow caller; this is not a multiplexed RemoteXPC channel.
public final class RemoteServiceDiscoveryPlistService: @unchecked Sendable {
    public enum ServiceError: Error, Equatable, Sendable {
        case invalidFrameLength
        case frameTooLarge(Int)
        case malformedPropertyList
        case unexpectedPropertyListRoot
    }

    public static let maximumPropertyListByteCount = 16 * 1_024 * 1_024
    private let stream: any AFCStreamConnection

    public init(stream: any AFCStreamConnection) {
        self.stream = stream
    }

    public func send(_ dictionary: [String: Any]) async throws {
        let payload = try PropertyListSerialization.data(
            fromPropertyList: dictionary, format: .xml, options: 0
        )
        guard !payload.isEmpty else { throw ServiceError.invalidFrameLength }
        guard payload.count <= Self.maximumPropertyListByteCount else {
            throw ServiceError.frameTooLarge(payload.count)
        }
        let count = UInt32(payload.count)
        var frame = Data([
            UInt8((count >> 24) & 0xff),
            UInt8((count >> 16) & 0xff),
            UInt8((count >> 8) & 0xff),
            UInt8(count & 0xff),
        ])
        frame.append(payload)
        try await stream.send(frame)
    }

    public func receive() async throws -> [String: Any] {
        let header = try await stream.receive(count: 4)
        guard header.count == 4 else { throw ServiceError.invalidFrameLength }
        let count =
            (UInt32(header[0]) << 24)
            | (UInt32(header[1]) << 16)
            | (UInt32(header[2]) << 8)
            | UInt32(header[3])
        guard count > 0 else { throw ServiceError.invalidFrameLength }
        guard count <= UInt32(Self.maximumPropertyListByteCount) else {
            throw ServiceError.frameTooLarge(Int(count))
        }
        let payload = try await stream.receive(count: Int(count))
        let object: Any
        do {
            object = try PropertyListSerialization.propertyList(
                from: payload, options: [], format: nil
            )
        } catch {
            throw ServiceError.malformedPropertyList
        }
        guard let dictionary = object as? [String: Any] else {
            throw ServiceError.unexpectedPropertyListRoot
        }
        return dictionary
    }

    public func sendReceive(_ dictionary: [String: Any]) async throws -> [String: Any] {
        try await send(dictionary)
        return try await receive()
    }

    public func close() {
        #if canImport(Network)
            (stream as? NetworkAFCStreamConnection)?.close()
        #endif
    }
}
