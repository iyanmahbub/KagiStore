//
//  RemoteServiceDiscoveryConnectionPlan.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import Foundation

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

    /// Builds the RSD endpoint from the parameters returned by an authenticated
    /// CDTunnel handshake; the caller still must ensure the negotiated route is active.
    public init(cdtunnelInfo: RemotePairingCDTunnelInfo) throws {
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
