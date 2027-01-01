//
//  TunnelDeviceLink.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// DeviceLink adapter for an already authenticated, route-authorized RSD
/// session. It intentionally does not manufacture a session from an imported
/// pairing file: callers must complete peer trust, Pair-Verify, CDTunnel,
/// packet-route activation and RSD identity validation before injecting one.
public final class TunnelDeviceLink: DeviceLink, @unchecked Sendable {
    private let lock = NSLock()
    private var storedState: DeviceLinkState = .disconnected
    private var storedDiagnostics = DeviceLinkDiagnostics.unavailable
    private var activeSession: RemoteServiceDiscoveryDeviceSession?

    public var hasTransport: Bool {
        lock.lock()
        defer { lock.unlock() }
        return activeSession != nil
    }

    public var state: DeviceLinkState {
        lock.lock()
        defer { lock.unlock() }
        return storedState
    }

    public var capabilities: DeviceLinkCapabilities {
        get async {
            guard let session = currentSession() else { return [] }
            return await session.negotiatedCapabilities()
        }
    }

    public var sessionIdentifier: String? {
        lock.lock()
        defer { lock.unlock() }
        return activeSession?.identifier
    }

    public var diagnostics: DeviceLinkDiagnostics {
        lock.lock()
        defer { lock.unlock() }
        return storedDiagnostics
    }

    public init() {}

    /// Creates a ready adapter from an already route-authorized RSD session.
    /// The session's initializer is public, but its underlying network session
    /// can only be obtained through the authenticated RSD route-authorization API.
    public init(authenticatedSession: RemoteServiceDiscoveryDeviceSession) {
        activeSession = authenticatedSession
        storedState = .ready(udid: authenticatedSession.deviceUDID)
        storedDiagnostics = DeviceLinkDiagnostics(
            stage: .negotiation,
            summary: "Authenticated RemotePairing and RSD service session is active.",
            recovery: "Disconnect and repeat Pair-Verify if the route or peer trust is lost.",
            occurredAt: Date()
        )
    }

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
        let session = lock.withLock { activeSession }
        guard let session else {
            setFailure("transport unavailable", diagnostic: .unavailable)
            throw DeviceLinkError.transportUnavailable
        }
        guard pairing?.identityKind == .deviceIdentifier,
            pairing?.deviceUDID.caseInsensitiveCompare(session.deviceUDID) == .orderedSame
        else {
            setFailure(
                "pairing identity mismatch",
                diagnostic: DeviceLinkDiagnostics(
                    stage: .authentication,
                    summary: "The selected pairing record does not identify the authenticated device.",
                    recovery: "Select the matching device pairing record and reconnect."
                )
            )
            throw DeviceLinkError.stalePairing
        }
        do {
            try await session.validateRoute()
        } catch {
            let mapped = Self.mapOperationError(error)
            setFailure(
                "authenticated route unavailable",
                diagnostic: DeviceLinkDiagnostics(
                    stage: .recovery,
                    summary: "The authenticated RSD route could not be validated.",
                    recovery: "Reconnect through the supported pairing and route-authorization flow.",
                    occurredAt: Date()
                )
            )
            throw mapped
        }
        let accepted = lock.withLock { () -> Bool in
            guard activeSession === session else { return false }
            storedState = .ready(udid: session.deviceUDID)
            return true
        }
        guard accepted else { throw DeviceLinkError.unauthenticated }
    }

    public func disconnect() async {
        let session = lock.withLock { () -> RemoteServiceDiscoveryDeviceSession? in
            let current = activeSession
            activeSession = nil
            storedState = .disconnected
            storedDiagnostics = .unavailable
            return current
        }
        await session?.closeAndRevokeRoute()
    }

    /// Reads the state without holding the lock across an await: the async
    /// listing path calls this and nothing else touches the lock there.
    private func currentState() -> DeviceLinkState {
        lock.lock()
        defer { lock.unlock() }
        return storedState
    }

    public func installPackage(at url: URL) async throws {
        guard let session = currentSession() else {
            throw DeviceLinkError.unauthenticated
        }
        try await requireAuthenticated(.installPackage, name: "app installation", using: session)
        do {
            _ = try await session.installPackage(at: url)
        } catch {
            let mapped = Self.mapOperationError(error)
            if mapped == .stalePairing {
                setFailure(
                    "authenticated route lost",
                    diagnostic: DeviceLinkDiagnostics(
                        stage: .recovery,
                        summary: "The authenticated packet route is no longer active.",
                        recovery: "Reconnect and repeat the peer trust and Pair-Verify flow.",
                        occurredAt: Date()
                    ))
            }
            throw mapped
        }
    }

    public func installedApps() async -> DeviceAppListing {
        if let session = currentSession() {
            do {
                try await requireAuthenticated(.listInstalledApps, name: "installed-app listing", using: session)
                return try await session.installedApps()
            } catch {
                let reason = Self.mapListingError(error)
                if reason == .staleSession {
                    setFailure(
                        "authenticated route lost",
                        diagnostic: DeviceLinkDiagnostics(
                            stage: .recovery,
                            summary: "The authenticated packet route is no longer active.",
                            recovery: "Reconnect and repeat the peer trust and Pair-Verify flow.",
                            occurredAt: Date()
                        ))
                }
                return .unavailable(reason, deviceUDID: session.deviceUDID, at: Date())
            }
        }
        let state = currentState()
        let supported = (await capabilities).contains(.listInstalledApps)
        // This adapter has no wire implementation, so there is nothing to ask.
        // It must not answer with an empty list: that would read as "the device
        // has no apps".
        switch state {
        case .ready(let udid):
            guard supported else {
                return .unavailable(
                    .capabilityNotNegotiated, deviceUDID: udid, at: Date())
            }
            return .unavailable(.noSupportedTransport, deviceUDID: udid, at: Date())
        case .failed:
            return .unavailable(.noSupportedTransport, deviceUDID: nil, at: Date())
        case .disconnected, .verifyingPairing, .openingTunnel, .negotiatingServices:
            return .unavailable(.unauthenticated, deviceUDID: nil, at: Date())
        }
    }

    public func renewProfile(bundleIdentifier: String) async throws -> Date {
        guard let session = currentSession() else { throw DeviceLinkError.unauthenticated }
        try await requireAuthenticated(.renewProvisioningProfile, name: "profile renewal", using: session)
        throw DeviceLinkError.unsupportedCapability(
            "profile renewal requires Apple Developer Portal issuance, not device Misagent"
        )
    }

    public func uninstallApplication(bundleIdentifier: String) async throws {
        guard let session = currentSession() else {
            throw DeviceLinkError.unauthenticated
        }
        try await requireAuthenticated(.removeApplication, name: "app removal", using: session)
        do {
            try await session.uninstall(bundleIdentifier: bundleIdentifier)
        } catch {
            throw Self.mapOperationError(error)
        }
    }

    public func provisioningProfiles() async throws -> [Data] {
        guard let session = currentSession() else { throw DeviceLinkError.unauthenticated }
        do {
            return try await session.provisioningProfiles()
        } catch {
            throw Self.mapOperationError(error)
        }
    }

    public func installProvisioningProfile(_ data: Data) async throws {
        guard let session = currentSession() else { throw DeviceLinkError.unauthenticated }
        do {
            try await session.installProvisioningProfile(data)
        } catch {
            throw Self.mapOperationError(error)
        }
    }

    public func removeProvisioningProfile(identifier: String) async throws {
        guard let session = currentSession() else { throw DeviceLinkError.unauthenticated }
        do {
            try await session.removeProvisioningProfile(identifier: identifier)
        } catch {
            throw Self.mapOperationError(error)
        }
    }

    private func currentSession() -> RemoteServiceDiscoveryDeviceSession? {
        lock.lock()
        defer { lock.unlock() }
        return activeSession
    }

    private static func mapOperationError(_ error: Error) -> DeviceLinkError {
        if error is CancellationError { return .cancelled }
        if let lifecycle = error as? RemotePairingAuthenticatedCDTunnelLifecycle.LifecycleError,
            lifecycle == .packetRouteNotActive
        {
            return .stalePairing
        }
        return .deviceRejected(error.localizedDescription)
    }

    private static func mapListingError(_ error: Error) -> DeviceListingUnavailability {
        if error is CancellationError { return .cancelled }
        if let lifecycle = error as? RemotePairingAuthenticatedCDTunnelLifecycle.LifecycleError,
            lifecycle == .packetRouteNotActive
        {
            return .staleSession
        }
        if let linkError = error as? DeviceLinkError {
            return DeviceListingUnavailability.unavailability(for: linkError)
        }
        return .deviceRejected
    }

    private func requireAuthenticated(
        _ capability: DeviceLinkCapabilities,
        name: String,
        using session: RemoteServiceDiscoveryDeviceSession
    ) async throws {
        lock.lock()
        let authenticated = storedState.isReady && activeSession === session
        lock.unlock()
        guard authenticated else { throw DeviceLinkError.unauthenticated }

        // Capability is derived from the authenticated RSD catalogue and a live
        // route lease, never from the mere existence of a session object.
        let negotiated = await session.negotiatedCapabilities()
        guard negotiated.contains(capability) else {
            throw DeviceLinkError.unsupportedCapability(name)
        }
    }

    private func setFailure(_ message: String, diagnostic: DeviceLinkDiagnostics) {
        lock.lock()
        storedState = .failed(message)
        storedDiagnostics = diagnostic
        lock.unlock()
    }
}
