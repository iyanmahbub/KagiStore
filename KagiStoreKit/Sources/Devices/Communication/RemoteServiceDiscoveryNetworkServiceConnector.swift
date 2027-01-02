//
//  RemoteServiceDiscoveryNetworkServiceConnector.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import Foundation
#if canImport(Network)
    @preconcurrency import Network

    /// Opens one advertised lockdown-style RSD service over an already established
    /// and authenticated device tunnel, then completes its RSDCheckin exchange.
    public enum RemoteServiceDiscoveryNetworkServiceConnector {
        public enum ConnectorError: Error, Equatable, Sendable {
            case serviceUsesRemoteXPC
        }

        public static func connectLockdownService(
            using plan: RemoteServiceDiscoveryConnectionPlan,
            timeout: TimeInterval = 12,
            escrowBag: Data? = nil
        ) async throws -> NetworkAFCStreamConnection {
            try await plan.validateRoute()
            guard plan.kind == .lockdownCheckin else {
                throw ConnectorError.serviceUsesRemoteXPC
            }

            let stream = try NetworkAFCStreamConnection(
                host: NWEndpoint.Host(plan.endpoint.host),
                port: plan.servicePort
            )
            do {
                try await stream.connect(timeout: timeout)
                let checkin = try RemoteServiceDiscoveryLockdownCheckinClient(
                    serviceName: plan.serviceName,
                    stream: stream
                )
                try await checkin.start(escrowBag: escrowBag)
                try await plan.validateRoute()
                return stream
            } catch {
                stream.close()
                throw error
            }
        }
    }
#endif
