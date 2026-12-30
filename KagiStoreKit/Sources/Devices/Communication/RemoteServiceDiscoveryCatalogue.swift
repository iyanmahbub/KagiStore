//
//  RemoteServiceDiscoveryCatalogue.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import Foundation

/// Transport advertised by one entry in an RSD Handshake response.
public enum RemoteServiceDiscoveryTransport: String, Sendable, Equatable {
    case remoteXPC
    case lockdown
}

/// One service published by the device's RSD endpoint.
public struct RemoteServiceDiscoveryService: Sendable, Equatable {
    public let name: String
    public let port: UInt16
    public let entitlement: String?
    public let serviceVersion: Int?
    public let transport: RemoteServiceDiscoveryTransport

    public init(
        name: String,
        port: UInt16,
        entitlement: String? = nil,
        serviceVersion: Int? = nil,
        transport: RemoteServiceDiscoveryTransport
    ) {
        self.name = name
        self.port = port
        self.entitlement = entitlement
        self.serviceVersion = serviceVersion
        self.transport = transport
    }
}

/// Validated, immutable result of decoding the *payload* of an RSD RemoteXPC
/// Handshake. This type does not implement RemoteXPC framing or claim that a
/// TLS-PSK byte stream is itself an RSD connection.
public struct RemoteServiceDiscoveryCatalogue: Sendable, Equatable {
    public enum CatalogueError: Error, Equatable, Sendable {
        case malformedPayload
        case unexpectedMessageType
        case unsupportedMessagingProtocolVersion
        case missingProperties
        case missingServices
        case tooManyServices
        case invalidServiceName
        case invalidServicePort(String)
        case invalidServiceProperties(String)
    }

    public static let maximumServiceCount = 512

    public let messagingProtocolVersion: Int
    public let deviceProperties: [String: RemotePairingJSON]
    public let services: [String: RemoteServiceDiscoveryService]
    public let peerUUID: UUID?

    private init(
        messagingProtocolVersion: Int,
        deviceProperties: [String: RemotePairingJSON],
        services: [String: RemoteServiceDiscoveryService],
        peerUUID: UUID?
    ) {
        self.messagingProtocolVersion = messagingProtocolVersion
        self.deviceProperties = deviceProperties
        self.services = services
        self.peerUUID = peerUUID
    }

    /// Decodes the JSON representation of a dictionary delivered by a
    /// RemoteXPC RSD Handshake. HTTP/2, XPC and binary-plist framing belong to
    /// the RemoteXPC transport adapter and must be decoded before this boundary.
    public static func decodeHandshakePayload(_ data: Data) throws -> Self {
        let raw: Any
        do {
            raw = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            throw CatalogueError.malformedPayload
        }
        guard let root = RemotePairingJSON(any: raw)?.objectValue else {
            throw CatalogueError.malformedPayload
        }
        guard root["MessageType"]?.stringValue == "Handshake" else {
            throw CatalogueError.unexpectedMessageType
        }
        guard let rawVersion = root["MessagingProtocolVersion"]?.numberValue,
            rawVersion.isFinite, rawVersion.rounded() == rawVersion,
            rawVersion >= 1, rawVersion <= Double(UInt16.max)
        else {
            throw CatalogueError.unsupportedMessagingProtocolVersion
        }
        let version = Int(rawVersion)
        guard let properties = root["Properties"]?.objectValue, !properties.isEmpty else {
            throw CatalogueError.missingProperties
        }
        guard let rawServices = root["Services"]?.objectValue else {
            throw CatalogueError.missingServices
        }
        guard rawServices.count <= maximumServiceCount else {
            throw CatalogueError.tooManyServices
        }

        var decoded: [String: RemoteServiceDiscoveryService] = [:]
        decoded.reserveCapacity(rawServices.count)
        for (name, value) in rawServices {
            guard !name.isEmpty, name.utf8.count <= 512,
                !name.contains("\\0")
            else {
                throw CatalogueError.invalidServiceName
            }
            guard let entry = value.objectValue, let rawPort = entry["Port"] else {
                throw CatalogueError.invalidServicePort(name)
            }

            let portValue: Int?
            switch rawPort {
            case .string(let text):
                portValue = Int(text)
            case .number(let number)
                where number.isFinite && number.rounded() == number
                    && number >= 1 && number <= Double(UInt16.max):
                portValue = Int(number)
            default:
                portValue = nil
            }
            guard let portValue, (1...Int(UInt16.max)).contains(portValue) else {
                throw CatalogueError.invalidServicePort(name)
            }

            let metadata = entry["Properties"]?.objectValue ?? [:]
            if let rawUsesRemoteXPC = metadata["UsesRemoteXPC"],
                rawUsesRemoteXPC.boolValue == nil
            {
                throw CatalogueError.invalidServiceProperties(name)
            }

            let serviceVersion: Int?
            if let rawVersion = metadata["ServiceVersion"] {
                guard let number = rawVersion.numberValue,
                    number.isFinite, number.rounded() == number,
                    number >= 0, number <= Double(Int32.max)
                else {
                    throw CatalogueError.invalidServiceProperties(name)
                }
                serviceVersion = Int(number)
            } else {
                serviceVersion = nil
            }

            decoded[name] = RemoteServiceDiscoveryService(
                name: name,
                port: UInt16(portValue),
                entitlement: entry["Entitlement"]?.stringValue,
                serviceVersion: serviceVersion,
                transport: metadata["UsesRemoteXPC"]?.boolValue == true
                    ? .remoteXPC : .lockdown
            )
        }

        return Self(
            messagingProtocolVersion: version,
            deviceProperties: properties,
            services: decoded,
            peerUUID: root["UUID"]?.stringValue.flatMap { UUID(uuidString: $0) }
        )
    }

    /// Decodes the RSD handshake from its native RemoteXPC object graph.
    /// Binary values in the RSD properties tree are rejected rather than coerced
    /// into strings, because doing so would lose their wire type.
    public static func decodeHandshakeObject(_ data: Data) throws -> Self {
        let value = try RemoteXPCObjectCodec.decode(data)
        guard case .dictionary(let root) = value,
            let jsonObject = jsonCompatibleObject(root)
        else {
            throw CatalogueError.malformedPayload
        }
        let payload: Data
        do {
            payload = try JSONSerialization.data(withJSONObject: jsonObject, options: [.sortedKeys])
        } catch {
            throw CatalogueError.malformedPayload
        }
        return try decodeHandshakePayload(payload)
    }

    private static func jsonCompatibleObject(
        _ values: [String: RemoteXPCValue]
    ) -> [String: Any]? {
        var result: [String: Any] = [:]
        result.reserveCapacity(values.count)
        for (key, value) in values {
            guard let converted = jsonCompatibleValue(value) else { return nil }
            result[key] = converted
        }
        return result
    }

    private static func jsonCompatibleValue(_ value: RemoteXPCValue) -> Any? {
        switch value {
        case .null:
            return NSNull()
        case .bool(let value):
            return value
        case .int64(let value):
            return NSNumber(value: value)
        case .uint64(let value):
            return NSNumber(value: value)
        case .double(let value):
            return value.isFinite ? NSNumber(value: value) : nil
        case .dateNanoseconds(let value):
            return NSNumber(value: value)
        case .string(let value):
            return value
        case .uuid(let value):
            return value.uuidString
        case .array(let values):
            var result: [Any] = []
            result.reserveCapacity(values.count)
            for item in values {
                guard let converted = jsonCompatibleValue(item) else { return nil }
                result.append(converted)
            }
            return result
        case .dictionary(let values):
            return jsonCompatibleObject(values)
        case .data, .fileTransfer:
            return nil
        }
    }

    /// Exact, case-sensitive lookup. Unknown service names remain unavailable.
    public func service(named name: String) -> RemoteServiceDiscoveryService? {
        services[name]
    }

    /// Device-advertised property lookup; values remain typed and unmodified.
    public func property(named name: String) -> RemotePairingJSON? {
        deviceProperties[name]
    }
}
