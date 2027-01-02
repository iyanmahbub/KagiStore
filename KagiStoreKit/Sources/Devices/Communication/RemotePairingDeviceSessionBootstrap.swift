//
//  RemotePairingDeviceSessionBootstrap.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
#if canImport(Network) && canImport(Security)
    @preconcurrency import Network

    /// Builds the complete authenticated device service session from a saved host
    /// pairing record, a separately confirmed peer trust pin, and a packet route
    /// supplied by the platform Packet Tunnel Provider integration.
    public enum RemotePairingDeviceSessionBootstrap {
        public enum BootstrapError: Error, Equatable, Sendable {
            case discoveredPeerIdentityMismatch
        }

        static func validateDiscoveredPeerIdentity(
            _ discoveredDevice: DiscoveredDevice,
            pairingRecord: PairingRecord,
            trustPin: RemotePairingPeerTrustPin
        ) throws {
            // Bonjour's TXT identifier is opaque: it is not the account
            // identifier captured in Pair-Setup M5. Match the advertised
            // authTag with the peer altIRK from the pairing record instead.
            // The independently approved Ed25519 pin remains the Pair-Verify
            // trust anchor and must refer to the same M5 peer identity.
            guard pairingRecord.format == .remotePairing,
                pairingRecord.identityKind == .deviceIdentifier,
                pairingRecord.deviceUDID.caseInsensitiveCompare(trustPin.deviceUDID) == .orderedSame,
                let pairedPeerIdentifier = pairingRecord.remotePairingPeerIdentifier,
                pairedPeerIdentifier == trustPin.peerIdentifier,
                discoveredDevice.matchesPairingRecord(pairingRecord)
            else { throw BootstrapError.discoveredPeerIdentityMismatch }
        }

        public typealias PacketTunnelConfigurator =
            @Sendable (RemotePairingCDTunnelInfo, String?) async throws -> Void

        /// Convenience entry point from the untrusted Bonjour discovery result.
        /// The endpoint is only a locator; the full Pair-Verify flow still runs.
        static func outerCarrierIPv6Address(from host: NWEndpoint.Host) -> String? {
            guard case .ipv6(let address) = host else { return nil }
            return String(address.debugDescription.split(separator: "%", maxSplits: 1).first ?? "")
        }

        public static func open(
            discoveredDevice: DiscoveredDevice,
            pairingRecord: PairingRecord,
            trustStore: RemotePairingPeerTrustStore,
            packetInterface: any RemotePairingCDTunnelPacketInterface,
            configurePacketTunnel: @escaping PacketTunnelConfigurator,
            rsdPeerIdentifier: UUID,
            timeout: TimeInterval = 12,
            escrowBag: Data? = nil
        ) async throws -> RemoteServiceDiscoveryDeviceSession {
            let pinned = try trustStore.load(deviceUDID: pairingRecord.deviceUDID)
            try validateDiscoveredPeerIdentity(\n                discoveredDevice, pairingRecord: pairingRecord, trustPin: pinned\n            )
            try await open(
                endpoint: discoveredDevice.remotePairingEndpoint,
                pairingRecord: pairingRecord,
                trustStore: trustStore,
                packetInterface: packetInterface,
                configurePacketTunnel: configurePacketTunnel,
                rsdPeerIdentifier: rsdPeerIdentifier,
                timeout: timeout,
                escrowBag: escrowBag
            )
        }

        public static func open(
            endpoint: NWEndpoint,
            pairingRecord: PairingRecord,
            trustStore: RemotePairingPeerTrustStore,
            packetInterface: any RemotePairingCDTunnelPacketInterface,
            configurePacketTunnel: @escaping PacketTunnelConfigurator,
            rsdPeerIdentifier: UUID,
            timeout: TimeInterval = 12,
            escrowBag: Data? = nil
        ) async throws -> RemoteServiceDiscoveryDeviceSession {
            let verified: RemotePairingVerifiedControlSession
            do {
                verified = try await RemotePairingPairVerifyCoordinator.verify(
                    endpoint: endpoint,
                    pairingRecord: pairingRecord,
                    trustStore: trustStore,
                    timeout: timeout
                )
            } catch {
                await packetInterface.close()
                throw error
            }
            let negotiator = RemotePairingTunnelListenerNegotiator(
                channel: verified.channel,
                transportProtocolType: .tcp
            )
            let lifecycle = RemotePairingAuthenticatedCDTunnelLifecycle(
                pairVerifySession: verified.pairVerifySession,
                controlHost: verified.controlHost,
                listenerNegotiator: negotiator
            )
            do {
                let packetRoute = try RemotePairingQUICPacketRoute(
                    host: verified.controlHost,
                    channel: verified.channel,
                    pairVerifySession: verified.pairVerifySession,
                    packetInterface: packetInterface,
                    listenerTimeout: timeout
                )
                let info = try await lifecycle.establish(
                    listenerTimeout: timeout,
                    tlsTimeout: timeout,
                    cdtunnelTimeout: timeout
                )
                try await configurePacketTunnel(
                    info, Self.outerCarrierIPv6Address(from: verified.controlHost))
                try await lifecycle.activatePacketRoute(using: packetRoute)
                let authorization = try await lifecycle.makeRSDRouteAuthorization(
                    expectedDeviceUDID: pairingRecord.deviceUDID
                )
                let rsd = try await RemoteServiceDiscoveryNetworkClient.connect(
                    using: authorization,
                    peerIdentifier: rsdPeerIdentifier,
                    timeout: timeout
                )
                return RemoteServiceDiscoveryDeviceSession(
                    session: rsd,
                    escrowBag: escrowBag
                )
            } catch {
                await lifecycle.cancel()
                await packetInterface.close()
                verified.close()
                throw error
            }
        }

        /// Returns the app's DeviceLink adapter after every authentication and
        /// route gate has succeeded. No partially connected link is returned.
        public static func openLink(
            discoveredDevice: DiscoveredDevice,
            pairingRecord: PairingRecord,
            trustStore: RemotePairingPeerTrustStore,
            packetInterface: any RemotePairingCDTunnelPacketInterface,
            configurePacketTunnel: @escaping PacketTunnelConfigurator,
            rsdPeerIdentifier: UUID,
            timeout: TimeInterval = 12,
            escrowBag: Data? = nil
        ) async throws -> TunnelDeviceLink {
            let session = try await open(
                discoveredDevice: discoveredDevice,
                pairingRecord: pairingRecord,
                trustStore: trustStore,
                packetInterface: packetInterface,
                configurePacketTunnel: configurePacketTunnel,
                rsdPeerIdentifier: rsdPeerIdentifier,
                timeout: timeout,
                escrowBag: escrowBag
            )
            return TunnelDeviceLink(authenticatedSession: session)
        }

    }
#endif
