//
//  TunnelDeviceLink.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Reserved adapter seam for the RemotePairing → authenticated tunnel → RSD
/// transport. KagiStore currently has no compatible wire implementation, so
/// this type performs no probes and sends no placeholder commands. In
/// particular, an injected byte-exchange closure is not treated as proof of
/// pairing or as authorization to install.
public final class TunnelDeviceLink: DeviceLink, @unchecked Sendable {
    private let lock = NSLock()
    private var storedState: DeviceLinkState = .disconnected
    private var storedDiagnostics = DeviceLinkDiagnostics.unavailable

    public var hasTransport: Bool { false }

    public var state: DeviceLinkState {
        lock.lock()
        defer { lock.unlock() }
        return storedState
    }

    public var capabilities: DeviceLinkCapabilities { [] }

    public var diagnostics: DeviceLinkDiagnostics {
        lock.lock()
        defer { lock.unlock() }
        return storedDiagnostics
    }

    public init() {}

    public func connect(pairing: PairingRecord?) async throws {
        if pairing == nil {
            setFailure(
                "pairing required",
                diagnostic: DeviceLinkDiagnostics(
                    stage: .pairing,
                    summary: "No pairing record was selected.",
                    recovery: "Pair the device through a supported Apple workflow and import its record."))
            throw DeviceLinkError.pairingRequired
        }
        setFailure("transport unavailable", diagnostic: .unavailable)
        throw DeviceLinkError.transportUnavailable
    }

    public func disconnect() async {
        setDisconnected()
    }

    private func setDisconnected() {
        lock.lock()
        storedState = .disconnected
        storedDiagnostics = .unavailable
        lock.unlock()
    }

    public func installPackage(at url: URL) async throws {
        try requireAuthenticated(.installPackage, name: "app installation")
    }

    public func installedApps() async throws -> [DeviceAppRecord] {
        try requireAuthenticated(.listInstalledApps, name: "installed-app listing")
        return []
    }

    public func renewProfile(bundleIdentifier: String) async throws -> Date {
        try requireAuthenticated(.renewProvisioningProfile, name: "profile renewal")
        throw DeviceLinkError.transportUnavailable
    }

    private func requireAuthenticated(_ capability: DeviceLinkCapabilities, name: String) throws {
        lock.lock()
        let authenticated = storedState.isReady
        let supported = capabilities.contains(capability)
        lock.unlock()
        guard authenticated else { throw DeviceLinkError.unauthenticated }
        guard supported else { throw DeviceLinkError.unsupportedCapability(name) }
    }

    private func setFailure(_ message: String, diagnostic: DeviceLinkDiagnostics) {
        lock.lock()
        storedState = .failed(message)
        storedDiagnostics = diagnostic
        lock.unlock()
    }
}
