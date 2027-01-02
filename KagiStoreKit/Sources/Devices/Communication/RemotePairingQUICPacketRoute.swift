//
//  RemotePairingQUICPacketRoute.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
#if canImport(Network) && canImport(Security)
    @preconcurrency import Network

    /// The packet carrier negotiated independently from the reliable TCP/TLS
    /// CDTunnel control stream. It opens a second createListener with QUIC
    /// DATAGRAM semantics, pins the QUIC TLS peer key from that authenticated
    /// response, and forwards complete IPv6 packets without inventing stream
    /// framing. The supplied packet interface must be owned/configured by the
    /// platform Packet Tunnel Provider.
    public actor RemotePairingQUICPacketRoute: RemotePairingCDTunnelPacketRoute {
        public enum RouteError: Error, Equatable, Sendable {
            case alreadyStarted
            case missingListenerResponse
            case invalidNegotiatedMTU
            case carrierNotReady
        }

        private let host: NWEndpoint.Host
        private let channel: RemotePairingTCPControlChannel
        private let pairVerifySession: RemotePairingPairVerifySession
        private let packetInterface: any RemotePairingCDTunnelPacketInterface
        private let listenerTimeout: TimeInterval
        private var transport: RemotePairingQUICDatagramTransport?
        private var bridge: RemotePairingCDTunnelPacketBridge?
        private var active = false

        public init(
            host: NWEndpoint.Host,
            channel: RemotePairingTCPControlChannel,
            pairVerifySession: RemotePairingPairVerifySession,
            packetInterface: any RemotePairingCDTunnelPacketInterface,
            listenerTimeout: TimeInterval = 12
        ) throws {
            guard listenerTimeout.isFinite, listenerTimeout > 0, listenerTimeout <= 30 else {
                throw RemotePairingQUICDatagramTransport.TransportError.invalidTimeout
            }
            self.host = host
            self.channel = channel
            self.pairVerifySession = pairVerifySession
            self.packetInterface = packetInterface
            self.listenerTimeout = listenerTimeout
        }

        public func activate(using info: RemotePairingCDTunnelInfo) async throws {
            guard !active, transport == nil, bridge == nil else {
                throw RouteError.alreadyStarted
            }
            let mtu = min(info.clientMTU, RemotePairingQUICConnectionFactory.defaultMaximumDatagramSize)
            guard (1_280...65_507).contains(mtu) else {
                throw RouteError.invalidNegotiatedMTU
            }

            let negotiator = RemotePairingTunnelListenerNegotiator(
                channel: channel,
                transportProtocolType: .quic
            )
            do {
                try await withTaskCancellationHandler {
                    try Task.checkCancellation()
                    try await withCheckedThrowingContinuation { continuation in
                        negotiator.start(
                            after: pairVerifySession,
                            timeout: listenerTimeout
                        ) { result in
                            continuation.resume(with: result)
                        }
                    }
                } onCancel: {
                    negotiator.cancel()
                }
                try Task.checkCancellation()
                guard let response = negotiator.listenerResponse else {
                    throw RouteError.missingListenerResponse
                }
                let datagramTransport = try await RemotePairingQUICConnectionFactory.connect(
                    host: host,
                    listenerResponse: response,
                    maximumDatagramSize: mtu
                )
                try Task.checkCancellation()
                transport = datagramTransport
                let packetBridge = try RemotePairingCDTunnelPacketBridge(
                    transport: datagramTransport,
                    packetInterface: packetInterface,
                    maximumTransmissionUnit: mtu
                )
                bridge = packetBridge
                try await packetBridge.start()
                try Task.checkCancellation()
                guard await packetBridge.state == .running else {
                    throw RouteError.carrierNotReady
                }
                active = true
            } catch {
                if let bridge {
                    await bridge.stop()
                } else {
                    await packetInterface.close()
                }
                await transport?.close()
                bridge = nil
                transport = nil
                active = false
                throw error
            }
        }

        public func isActive() async -> Bool {
            guard active, let bridge else { return false }
            return await bridge.state == .running
        }

        public func close() async {
            active = false
            await bridge?.stop()
            await transport?.close()
            bridge = nil
            transport = nil
            await packetInterface.close()
        }
    }
#endif
