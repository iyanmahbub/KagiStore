//
//  RemoteServiceDiscoveryLockdownCheckin.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import Foundation

/// Performs the RSDCheckin exchange for an advertised lockdown-style service.
///
/// The supplied stream must already be connected to the exact service port
/// advertised by the authenticated RSD catalogue. This client does not open
/// sockets, select ports, or manufacture escrow credentials.
public actor RemoteServiceDiscoveryLockdownCheckinClient {
    public enum CheckinError: Error, Equatable, Sendable {
        case invalidServiceName
        case invalidEscrowBag
        case invalidFrameLength
        case malformedPropertyList
        case unexpectedCheckinResponse
        case unexpectedStartServiceResponse
        case serviceRejected(String)
    }

    public static let maximumPropertyListByteCount = 8 * 1_024 * 1_024
    public static let protocolVersion = "2"

    private let serviceName: String
    private let stream: any AFCStreamConnection

    public init(serviceName: String, stream: any AFCStreamConnection) throws {
        guard !serviceName.isEmpty, serviceName.utf8.count <= 512,
            !serviceName.contains("\0")
        else {
            throw CheckinError.invalidServiceName
        }
        self.serviceName = serviceName
        self.stream = stream
    }

    /// Completes both documented replies: RSDCheckin, then StartService.
    /// EscrowBag is optional and must be supplied by the authenticated pairing
    /// record owner; this API never derives it from a UDID or device property.
    public func start(escrowBag: Data? = nil) async throws {
        if let escrowBag, escrowBag.isEmpty {
            throw CheckinError.invalidEscrowBag
        }

        var request: [String: Any] = [
            "Label": "KagiStore",
            "ProtocolVersion": Self.protocolVersion,
            "Request": "RSDCheckin",
        ]
        if let escrowBag {
            request["EscrowBag"] = escrowBag
        }

        try await sendPropertyList(request)
        let checkinReply = try await receivePropertyList()
        guard checkinReply["Request"] as? String == "RSDCheckin" else {
            throw CheckinError.unexpectedCheckinResponse
        }
        if let rawError = checkinReply["Error"] {
            guard let error = rawError as? String else {
                throw CheckinError.unexpectedCheckinResponse
            }
            throw CheckinError.serviceRejected("\(serviceName): \(error)")
        }

        let serviceReply = try await receivePropertyList()
        guard serviceReply["Request"] as? String == "StartService" else {
            throw CheckinError.unexpectedStartServiceResponse
        }
        if let error = serviceReply["Error"] as? String {
            throw CheckinError.serviceRejected("\(serviceName): \(error)")
        }
    }

    private func sendPropertyList(_ object: [String: Any]) async throws {
        let payload = try PropertyListSerialization.data(
            fromPropertyList: object,
            format: .xml,
            options: 0
        )
        guard !payload.isEmpty, payload.count <= Self.maximumPropertyListByteCount else {
            throw CheckinError.invalidFrameLength
        }
        let length = UInt32(payload.count)
        var frame = Data([
            UInt8((length >> 24) & 0xff),
            UInt8((length >> 16) & 0xff),
            UInt8((length >> 8) & 0xff),
            UInt8(length & 0xff),
        ])
        frame.append(payload)
        try await stream.send(frame)
    }

    private func receivePropertyList() async throws -> [String: Any] {
        let header = try await stream.receive(count: 4)
        guard header.count == 4 else { throw CheckinError.invalidFrameLength }
        let length =
            (UInt32(header[header.startIndex]) << 24)
            | (UInt32(header[header.startIndex + 1]) << 16)
            | (UInt32(header[header.startIndex + 2]) << 8)
            | UInt32(header[header.startIndex + 3])
        guard length > 0, length <= UInt32(Self.maximumPropertyListByteCount) else {
            throw CheckinError.invalidFrameLength
        }
        let payload = try await stream.receive(count: Int(length))
        let object: Any
        do {
            object = try PropertyListSerialization.propertyList(
                from: payload,
                options: [],
                format: nil
            )
        } catch {
            throw CheckinError.malformedPropertyList
        }
        guard let dictionary = object as? [String: Any] else {
            throw CheckinError.malformedPropertyList
        }
        return dictionary
    }
}
