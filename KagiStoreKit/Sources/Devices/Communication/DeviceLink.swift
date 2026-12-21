//
//  DeviceLink.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Connection state of a device link.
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

/// The transport KagiStore uses to reach a device's developer services.
///
/// The link is deliberately small: connect, report state, install a
/// package, list installed apps, renew a profile. Concrete transports —
/// the loopback tunnel on iOS 27+, or an imported pairing record on older
/// systems — implement it; the pipeline only ever sees this protocol.
public protocol DeviceLink: AnyObject, Sendable {
    var state: DeviceLinkState { get async }

    /// Establishes the link, using the given pairing record.
    func connect(pairing: PairingRecord?) async throws

    /// Drops the link.
    func disconnect() async

    /// Installs a signed package on the device.
    func installPackage(at url: URL) async throws

    /// Lists sideloaded applications currently installed.
    func installedApps() async throws -> [DeviceAppRecord]

    /// Renews the provisioning profile for a bundle identifier in place.
    func renewProfile(bundleIdentifier: String) async throws -> Date
}

/// A link that reports itself unavailable until a transport is configured.
///
/// Used as the default so the app runs (and tests pass) on machines with
/// no device services; the app composition replaces it with a tunnel link.
public final class NullDeviceLink: DeviceLink, @unchecked Sendable {
    public private(set) var state: DeviceLinkState = .disconnected

    public init() {}

    public func connect(pairing: PairingRecord?) async throws {
        state = .failed("No device transport is configured.")
        throw StoreError.deviceNotConnected
    }

    public func disconnect() async {
        state = .disconnected
    }

    public func installPackage(at url: URL) async throws {
        throw StoreError.deviceNotConnected
    }

    public func installedApps() async throws -> [DeviceAppRecord] {
        throw StoreError.deviceNotConnected
    }

    public func renewProfile(bundleIdentifier: String) async throws -> Date {
        throw StoreError.deviceNotConnected
    }
}
