//
//  DeviceLink.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Connection state of a device link. `.ready` is reserved for a session
/// whose pairing identity and authenticated peer identity have both been
/// verified by a concrete transport adapter.
public enum DeviceLinkState: Equatable, Sendable {
    case disconnected
    case verifyingPairing
    case openingTunnel
    case negotiatingServices
    case ready(udid: String)
    case failed(String)

    public var isReady: Bool {
        if case .ready = self { return true }
        return false
    }
}

/// Operations the authenticated session explicitly negotiated with a device.
public struct DeviceLinkCapabilities: OptionSet, Sendable, Equatable {
    public let rawValue: UInt16

    public init(rawValue: UInt16) { self.rawValue = rawValue }

    public static let installPackage = Self(rawValue: 1 << 0)
    public static let listInstalledApps = Self(rawValue: 1 << 1)
    public static let renewProvisioningProfile = Self(rawValue: 1 << 2)
    public static let cancelInstall = Self(rawValue: 1 << 3)
    public static let allKnown: Self = [
        .installPackage, .listInstalledApps,
        .renewProvisioningProfile, .cancelInstall,
    ]
}

/// Secret-free diagnostics for the last link attempt.
public struct DeviceLinkDiagnostics: Sendable, Equatable {
    public enum Stage: String, Sendable {
        case idle, discovery, pairing, authentication, tunnel, negotiation, installation, recovery
    }

    public let stage: Stage
    public let summary: String
    public let recovery: String
    public let occurredAt: Date?

    public init(stage: Stage, summary: String, recovery: String, occurredAt: Date? = nil) {
        self.stage = stage
        self.summary = summary
        self.recovery = recovery
        self.occurredAt = occurredAt
    }

    public static let unavailable = Self(
        stage: .idle,
        summary: "No authenticated device transport is configured in this build.",
        recovery: "Use the existing OTA handoff or export workflow. Pairing-file import alone does not establish a session.")
}

public enum DeviceLinkError: Error, LocalizedError, Sendable, Equatable {
    case transportUnavailable
    case pairingRequired
    case stalePairing
    case unauthenticated
    case unsupportedCapability(String)
    case deviceRejected(String)
    case timedOut
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .transportUnavailable:
            return "An authenticated device transport is not configured."
        case .pairingRequired:
            return "Pair this device with a supported host, then import the resulting pairing record."
        case .stalePairing:
            return "The device no longer accepts this pairing record. Pair again with the supported host and replace the saved record."
        case .unauthenticated:
            return "The device session was not authenticated; no device operation was started."
        case .unsupportedCapability(let capability):
            return "The authenticated device did not negotiate the required capability: \(capability)."
        case .deviceRejected(let reason):
            return "The device rejected the operation: \(reason)"
        case .timedOut:
            return "The device did not respond before the operation timed out. Reconnect and retry if the device is available."
        case .cancelled:
            return "The device operation was cancelled."
        }
    }
}

/// An app installed on the linked device.
public struct DeviceAppRecord: Codable, Hashable, Sendable {
    public let bundleIdentifier: String
    public let name: String
    public let versionString: String
    /// Whether KagiStore considers it sideloaded rather than system-owned.
    public let isSideloaded: Bool

    public init(
        bundleIdentifier: String, name: String, versionString: String,
        isSideloaded: Bool = true
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.name = name
        self.versionString = versionString
        self.isSideloaded = isSideloaded
    }
}

/// Authenticated device session boundary. Discovery is intentionally a
/// separate service: an mDNS result is never a pairing credential or proof
/// of peer identity. Only a protocol adapter that verifies the pairing and
/// session may transition this link to `.ready` or expose capabilities.
public protocol DeviceLink: AnyObject, Sendable {
    var state: DeviceLinkState { get async }
    var capabilities: DeviceLinkCapabilities { get async }
    var diagnostics: DeviceLinkDiagnostics { get async }

    func connect(pairing: PairingRecord?) async throws
    func disconnect() async
    func installPackage(at url: URL) async throws
    /// What the device has installed.
    ///
    /// Returns a listing or a typed unavailability — never an empty array to mean
    /// "nothing was retrieved". An empty page is a claim that the device has no
    /// apps, and only a device that answered may make it.
    func installedApps() async -> DeviceAppListing
    func renewProfile(bundleIdentifier: String) async throws -> Date
}

extension DeviceLink {
    /// Opaque session handle, when the adapter has one. Not a credential.
    public var sessionIdentifier: String? { nil }
}

/// A link that fails closed until an authenticated transport is configured.
public final class NullDeviceLink: DeviceLink, @unchecked Sendable {
    public private(set) var state: DeviceLinkState = .disconnected
    public var capabilities: DeviceLinkCapabilities { [] }
    public var diagnostics: DeviceLinkDiagnostics { .unavailable }

    public init() {}

    public func connect(pairing: PairingRecord?) async throws {
        state = .failed("transport unavailable")
        throw DeviceLinkError.transportUnavailable
    }

    public func disconnect() async { state = .disconnected }

    public func installPackage(at url: URL) async throws {
        throw DeviceLinkError.transportUnavailable
    }

    public func installedApps() async -> DeviceAppListing {
        .unavailable(.noSupportedTransport, deviceUDID: nil, at: Date())
    }

    public func renewProfile(bundleIdentifier: String) async throws -> Date {
        throw DeviceLinkError.transportUnavailable
    }
}
