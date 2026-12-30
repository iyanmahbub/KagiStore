//
//  RemoteServiceDiscoveryConnectionPlan.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import Foundation

/// Opaque proof that a packet route was activated for one expected device.
/// Its initializer is module-internal so callers cannot mint route authority
/// from an address, Bonjour result, or imported pairing file.
public struct RemoteServiceDiscoveryRouteAuthorization: Sendable {
    public let endpoint: RemoteServiceDiscoveryEndpoint
    public let expectedDeviceUDID: String
    private let lifecycle: RemotePairingAuthenticatedCDTunnelLifecycle

    init(
        endpoint: RemoteServiceDiscoveryEndpoint,
        expectedDeviceUDID: String,
        lifecycle: RemotePairingAuthenticatedCDTunnelLifecycle
    ) {
        self.endpoint = endpoint
        self.expectedDeviceUDID = expectedDeviceUDID
        self.lifecycle = lifecycle
    }

    /// A previously minted token is revoked when its owning route is closed.
    public func validate() async throws {
        try await lifecycle.validateRSDRouteAuthorization()
    }
}

/// A validated endpoint for the RSD socket. The address must already be
/// reachable through an authenticated device tunnel; this value does not
/// create or imply that tunnel.
public struct RemoteServiceDiscoveryEndpoint: Sendable, Equatable {
    public let host: String
    public let port: UInt16

    public init(host: String, port: UInt16) throws {
        let normalizedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedHost.isEmpty, normalizedHost.utf8.count <= 255,
            !normalizedHost.contains("\0"), port != 0
        else {
            throw RemoteServiceDiscoveryConnectionPlan.PlanError.invalidEndpoint
        }
        self.host = normalizedHost
        self.port = port
    }

    /// Internal: only the authenticated lifecycle may convert negotiated
    /// CDTunnel parameters into an endpoint for route-authorized RSD access.
    init(cdtunnelInfo: RemotePairingCDTunnelInfo) throws {
        try self.init(
            host: cdtunnelInfo.serverAddress,
            port: cdtunnelInfo.serverRSDPort
        )
    }
}

/// An explicit, source-backed routing decision for one advertised RSD service.
public struct RemoteServiceDiscoveryConnectionPlan: Sendable, Equatable {
    public enum PlanError: Error, Equatable, Sendable {
        case invalidEndpoint
        case invalidServiceName
        case serviceNotAdvertised(String)
    }

    public enum ConnectionKind: Sendable, Equatable {
        /// Open a TCP byte stream and complete the RSDCheckin exchange before
        /// exposing the service to a caller.
        case lockdownCheckin
        /// Open a fresh RemoteXPC-over-HTTP/2 client session on this port.
        case remoteXPC
    }

    public let endpoint: RemoteServiceDiscoveryEndpoint
    public let serviceName: String
    public let servicePort: UInt16
    public let kind: ConnectionKind
    public let entitlement: String?
    public let serviceVersion: Int?

    /// Resolves only services explicitly advertised by the authenticated RSD
    /// catalogue. No conventional/default port fallback is permitted.
    public static func resolve(
        endpoint: RemoteServiceDiscoveryEndpoint,
        catalogue: RemoteServiceDiscoveryCatalogue,
        serviceName: String
    ) throws -> Self {
        guard !serviceName.isEmpty, serviceName.utf8.count <= 512,
            !serviceName.contains("\0")
        else {
            throw PlanError.invalidServiceName
        }
        guard let service = catalogue.service(named: serviceName) else {
            throw PlanError.serviceNotAdvertised(serviceName)
        }
        return Self(
            endpoint: endpoint,
            serviceName: service.name,
            servicePort: service.port,
            kind: service.transport == .remoteXPC ? .remoteXPC : .lockdownCheckin,
            entitlement: service.entitlement,
            serviceVersion: service.serviceVersion
        )
    }
}
