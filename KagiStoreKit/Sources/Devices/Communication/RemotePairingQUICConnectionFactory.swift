//
//  RemotePairingQUICConnectionFactory.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import Dispatch
import Foundation
#if canImport(Network) && canImport(Security)
    @preconcurrency import Network
    import Security

    /// Creates the authenticated QUIC DATAGRAM flow advertised by an authenticated
    /// RemotePairing createListener response.
    ///
    /// QUIC uses TLS 1.3, so the older Network.framework TLS-PSK API is not used
    /// here. Instead, the peer's RFC 7250 raw public key is pinned to the key returned
    /// inside the already-authenticated Pair-Verify control channel.
    public enum RemotePairingQUICConnectionFactory {
        public enum FactoryError: Error, Equatable, Sendable {
            case invalidListenerResponse
            case invalidDatagramLimit
            case invalidEndpoint
        }

        public static let defaultMaximumDatagramSize = 1_500

        /// Builds a QUIC DATAGRAM transport. The returned transport is not connected
        /// until `connect()` succeeds and its TLS peer key has passed the pin check.
        public static func makeTransport(
            host: NWEndpoint.Host,
            listenerResponse: RemotePairingTunnelListenerResponse,
            maximumDatagramSize: Int = defaultMaximumDatagramSize,
            queue: DispatchQueue = DispatchQueue(
                label: "app.kagistore.remote-pairing.quic-connection",
                qos: .userInitiated
            )
        ) throws -> RemotePairingQUICDatagramTransport {
            guard (1_280...65_507).contains(maximumDatagramSize) else {
                throw FactoryError.invalidDatagramLimit
            }
            let expectedPublicKey = listenerResponse.deviceRawPublicKey
            let serviceName = listenerResponse.serviceName
            guard (32...4_096).contains(expectedPublicKey.count),
                !serviceName.isEmpty,
                serviceName.utf8.count <= 255,
                !serviceName.contains("\0"),
                let port = NWEndpoint.Port(rawValue: listenerResponse.port)
            else {
                throw FactoryError.invalidListenerResponse
            }

            let quicOptions = NWProtocolQUIC.Options(alpn: [serviceName])
            quicOptions.isDatagram = true
            quicOptions.maxDatagramFrameSize = maximumDatagramSize

            // The createListener response is encrypted and authenticated by the
            // Pair-Verify session. Pin the exact SPKI bytes exposed by the QUIC TLS
            // handshake; never accept a system-trusted but differently keyed peer.
            let verificationQueue = DispatchQueue(
                label: "app.kagistore.remote-pairing.quic-peer-verification",
                qos: .userInitiated
            )
            sec_protocol_options_set_verify_block(
                quicOptions.securityProtocolOptions,
                { metadata, _, complete in
                    guard let peerKey = sec_protocol_metadata_copy_peer_public_key(metadata) else {
                        complete(false)
                        return
                    }
                    var mappedBytes: UnsafePointer<UInt8>?
                    var mappedLength = 0
                    guard
                        let mappedKey = dispatch_data_create_map(
                            peerKey,
                            &mappedBytes,
                            &mappedLength
                        ), let mappedBytes
                    else {
                        complete(false)
                        return
                    }
                    let actualPublicKey = Data(bytes: UnsafeRawPointer(mappedBytes), count: mappedLength)
                    withExtendedLifetime(mappedKey) {
                        complete(
                            Self.matchesPeerPublicKey(
                                actual: actualPublicKey,
                                expected: expectedPublicKey
                            ))
                    }
                },
                verificationQueue
            )

            let parameters = NWParameters(quic: quicOptions)
            let endpoint = NWEndpoint.hostPort(host: host, port: port)
            let connection = NWConnection(to: endpoint, using: parameters)
            return try RemotePairingQUICDatagramTransport(
                connection: connection,
                maximumDatagramSize: maximumDatagramSize,
                queue: queue
            )
        }

        /// Connects and returns only after QUIC TLS authentication has completed.
        public static func connect(
            host: NWEndpoint.Host,
            listenerResponse: RemotePairingTunnelListenerResponse,
            maximumDatagramSize: Int = defaultMaximumDatagramSize,
            queue: DispatchQueue = DispatchQueue(
                label: "app.kagistore.remote-pairing.quic-connection",
                qos: .userInitiated
            )
        ) async throws -> RemotePairingQUICDatagramTransport {
            let transport = try makeTransport(
                host: host,
                listenerResponse: listenerResponse,
                maximumDatagramSize: maximumDatagramSize,
                queue: queue
            )
            do {
                try await transport.connect()
                return transport
            } catch {
                await transport.close()
                throw error
            }
        }

        /// Exact comparison is appropriate here: both values are public key material,
        /// and accepting a prefix, certificate subject, or key hash would weaken the pin.
        static func matchesPeerPublicKey(actual: Data, expected: Data) -> Bool {
            !actual.isEmpty && !expected.isEmpty && actual == expected
        }
    }
#endif
