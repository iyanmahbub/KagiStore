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
        case installStatus
        case cancelInstall
        case resolveInterruptedInstall
        case uninstallApplication
    }

    public let version: Int
    public let requestID: UUID
    public let operation: Operation
    public let fileName: String?
    public let sha256: String?
    public let bundleIdentifier: String?
    public let pageOffset: Int?
    public let pageLimit: Int?
    public let operationID: UUID?

    public init(
        operation: Operation,
        requestID: UUID = UUID(),
        fileName: String? = nil,
        sha256: String? = nil,
        bundleIdentifier: String? = nil,
        pageOffset: Int? = nil,
        pageLimit: Int? = nil,
        operationID: UUID? = nil
    ) {
        self.version = 1
        self.requestID = requestID
        self.operation = operation
        self.fileName = fileName
        self.sha256 = sha256
        self.bundleIdentifier = bundleIdentifier
        self.pageOffset = pageOffset
        self.pageLimit = pageLimit
        self.operationID = operationID
    }
}

public struct RemotePairingProviderResponse: Codable, Sendable {
    public let version: Int
    public let requestID: UUID
    public let succeeded: Bool
    public let state: String
    public let message: String?
    public let apps: [DeviceAppRecord]?
    public let totalCount: Int?
    public let nextOffset: Int?
    public let isComplete: Bool?
    public let progressFraction: Double?
    public let progressStage: String?
    public let capabilitiesRawValue: UInt16?

    /// A terminal provider state means the extension no longer needs the
    /// shared IPA and the host may safely remove its staged transfer copy.
    public var installHasReachedTerminalState: Bool {
        ["installed", "failed", "cancelled", "abandoned"].contains(state)
    }

    public init(
        requestID: UUID,
        succeeded: Bool,
        state: String,
        message: String? = nil,
        apps: [DeviceAppRecord]? = nil,
        totalCount: Int? = nil,
        nextOffset: Int? = nil,
        isComplete: Bool? = nil,
        progressFraction: Double? = nil,
        progressStage: String? = nil,
        capabilitiesRawValue: UInt16? = nil
    ) {
        self.version = 1
        self.requestID = requestID
        self.succeeded = succeeded
        self.state = state
        self.message = message.map { String($0.prefix(512)) }
        self.apps = apps
        self.totalCount = totalCount
        self.nextOffset = nextOffset
        self.isComplete = isComplete
        self.progressFraction = progressFraction.map { min(max($0, 0), 1) }
        self.progressStage = progressStage.map { String($0.prefix(80)) }
        self.capabilitiesRawValue = capabilitiesRawValue
    }
}
