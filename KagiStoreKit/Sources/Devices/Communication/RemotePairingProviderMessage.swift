//
//  RemotePairingProviderMessage.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Versioned, bounded control messages between the containing app and its
/// Packet Tunnel Provider. Pairing secrets and peer public keys are never
/// accepted over this IPC channel.
public struct RemotePairingProviderRequest: Codable, Sendable {
    public enum Operation: String, Codable, Sendable {
        case status
        case listInstalledApps
        case installPackage
        case uninstallApplication
    }

    public let version: Int
    public let requestID: UUID
    public let operation: Operation
    public let fileName: String?
    public let sha256: String?
    public let bundleIdentifier: String?

    public init(
        operation: Operation,
        requestID: UUID = UUID(),
        fileName: String? = nil,
        sha256: String? = nil,
        bundleIdentifier: String? = nil
    ) {
        self.version = 1
        self.requestID = requestID
        self.operation = operation
        self.fileName = fileName
        self.sha256 = sha256
        self.bundleIdentifier = bundleIdentifier
    }
}

public struct RemotePairingProviderResponse: Codable, Sendable {
    public let version: Int
    public let requestID: UUID
    public let succeeded: Bool
    public let state: String
    public let message: String?
    public let apps: [DeviceAppRecord]?

    public init(
        requestID: UUID,
        succeeded: Bool,
        state: String,
        message: String? = nil,
        apps: [DeviceAppRecord]? = nil
    ) {
        self.version = 1
        self.requestID = requestID
        self.succeeded = succeeded
        self.state = state
        self.message = message.map { String($0.prefix(512)) }
        self.apps = apps
    }
}
