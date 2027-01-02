//
//  RemotePairingNetworkExtensionPacketInterface.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import Foundation
#if canImport(NetworkExtension) && canImport(Darwin)
    import NetworkExtension
    import Darwin

    /// Bridges NEPacketTunnelFlow to the packet-interface contract used by CDTunnel.
    /// This object must be created by a Packet Tunnel Provider extension that owns
    /// the flow; the containing app cannot create a packet tunnel by itself.
    public actor RemotePairingNetworkExtensionPacketInterface:
        RemotePairingCDTunnelPacketInterface
    {

        public enum InterfaceError: Error, Equatable, Sendable {
            case closed
            case writeRejected
            case mismatchedProtocolMetadata
            case packetBufferLimitExceeded
        }

        public static let maximumPendingPacketCount = 64
        public static let maximumPendingByteCount = 1_048_576

        private let flow: NEPacketTunnelFlow
        private var pendingPackets: [Data] = []
        private var pendingPacketByteCount = 0
        private var pendingRead: CheckedContinuation<Data?, Error>?
        private var isClosed = false
        private var readInFlight = false

        public init(flow: NEPacketTunnelFlow) {
            self.flow = flow
        }

        public func readPacket() async throws -> Data? {
            if !pendingPackets.isEmpty {
                let packet = pendingPackets.removeFirst()
                pendingPacketByteCount -= packet.count
                return packet
            }
            guard !isClosed else { return nil }
            guard pendingRead == nil else { throw InterfaceError.mismatchedProtocolMetadata }

            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    guard !Task.isCancelled else {
                        isClosed = true
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    pendingRead = continuation
                    beginReadIfNeeded()
                }
            } onCancel: {
                Task { await self.cancelPendingRead() }
            }
        }

        public func writePacket(_ packet: Data) async throws {
            guard !isClosed else { throw InterfaceError.closed }
            guard !packet.isEmpty else { throw InterfaceError.writeRejected }
            let accepted = flow.writePackets(
                [packet],
                withProtocols: [NSNumber(value: AF_INET6)]
            )
            guard accepted else { throw InterfaceError.writeRejected }
        }

        public func close() async {
            guard !isClosed else { return }
            isClosed = true
            pendingPackets.removeAll(keepingCapacity: false)
            pendingPacketByteCount = 0
            let continuation = pendingRead
            pendingRead = nil
            continuation?.resume(returning: nil)
        }

        private func cancelPendingRead() {
            isClosed = true
            pendingPackets.removeAll(keepingCapacity: false)
            pendingPacketByteCount = 0
            let continuation = pendingRead
            pendingRead = nil
            continuation?.resume(throwing: CancellationError())
        }

        private func beginReadIfNeeded() {
            guard !isClosed, !readInFlight, pendingRead != nil else { return }
            readInFlight = true
            flow.readPackets { [weak self] packets, protocolNumbers in
                Task { await self?.consume(packets: packets, protocols: protocolNumbers) }
            }
        }

        private func failPendingRead(_ error: InterfaceError) {
            isClosed = true
            pendingPackets.removeAll(keepingCapacity: false)
            pendingPacketByteCount = 0
            let continuation = pendingRead
            pendingRead = nil
            continuation?.resume(throwing: error)
        }

        private func consume(packets: [Data], protocols: [NSNumber]) {
            readInFlight = false
            guard !isClosed else { return }

            guard packets.count == protocols.count else {
                // Packet/protocol metadata is part of the packet boundary. A
                // mismatch makes the batch ambiguous, so poison this interface
                // instead of allowing a later read to continue on uncertain state.
                failPendingRead(InterfaceError.mismatchedProtocolMetadata)
                return
            }

            let ipv6Packets = zip(packets, protocols).compactMap { packet, number in
                number.intValue == AF_INET6 ? packet : nil
            }
            var incomingByteCount = 0
            for packet in ipv6Packets {
                let (next, overflow) = incomingByteCount.addingReportingOverflow(packet.count)
                guard !overflow else {
                    failPendingRead(InterfaceError.packetBufferLimitExceeded)
                    return
                }
                incomingByteCount = next
            }
            guard ipv6Packets.count <= Self.maximumPendingPacketCount - pendingPackets.count,
                incomingByteCount <= Self.maximumPendingByteCount - pendingPacketByteCount
            else {
                failPendingRead(InterfaceError.packetBufferLimitExceeded)
                return
            }
            pendingPackets.append(contentsOf: ipv6Packets)
            pendingPacketByteCount += incomingByteCount

            if let continuation = pendingRead {
                if !pendingPackets.isEmpty {
                    pendingRead = nil
                    let packet = pendingPackets.removeFirst()
                    pendingPacketByteCount -= packet.count
                    continuation.resume(returning: packet)
                } else {
                    // Non-IPv6 packets are intentionally discarded; keep waiting
                    // for the next IPv6 packet rather than leaking another family.
                    beginReadIfNeeded()
                }
            }
        }
    }
    /// Builds the IPv6 interface settings negotiated by CDTunnel. The provider
    /// excludes the peer endpoint itself from the tunnel route to avoid routing
    /// the outer QUIC carrier back into its own packet flow.
    public enum RemotePairingNetworkExtensionSettings {
        public enum SettingsError: Error, Equatable, Sendable {
            case invalidIPv6Address
            case invalidMTU
        }

        public static func make(
            from info: RemotePairingCDTunnelInfo,
            excludingIPv6Addresses outerCarrierAddresses: [String] = []
        ) throws -> NEPacketTunnelNetworkSettings {
            guard (1_280...65_535).contains(info.clientMTU) else {
                throw SettingsError.invalidMTU
            }
            for address in [info.clientAddress, info.clientNetmask, info.serverAddress]
                + outerCarrierAddresses
            {
                guard isIPv6(address) else { throw SettingsError.invalidIPv6Address }
            }
            guard let clientPrefixLength = ipv6PrefixLength(info.clientNetmask) else {
                throw SettingsError.invalidIPv6Address
            }

            let settings = NEPacketTunnelNetworkSettings(
                tunnelRemoteAddress: info.serverAddress
            )
            let ipv6 = NEIPv6Settings(
                addresses: [info.clientAddress],
                networkPrefixLengths: [NSNumber(value: clientPrefixLength)]
            )
            ipv6.includedRoutes = [
                NEIPv6Route(destinationAddress: "::", networkPrefixLength: NSNumber(value: 0))
            ]
            let excludedAddresses = Set([info.serverAddress] + outerCarrierAddresses)
            ipv6.excludedRoutes = excludedAddresses.sorted().map { address in
                NEIPv6Route(
                    destinationAddress: address,
                    networkPrefixLength: NSNumber(value: 128)
                )
            }
            settings.ipv6Settings = ipv6
            settings.mtu = NSNumber(value: info.clientMTU)
            return settings
        }

        private static func ipv6PrefixLength(_ value: String) -> Int? {
            var address = in6_addr()
            guard value.withCString({ inet_pton(AF_INET6, $0, &address) == 1 }) else {
                return nil
            }
            let bytes = withUnsafeBytes(of: &address) { Array($0) }
            guard bytes.contains(where: { $0 != 0 }) else { return nil }
            var prefixLength = 0
            var sawZero = false
            for byte in bytes {
                for bit in stride(from: 7, through: 0, by: -1) {
                    let isSet = (byte & (UInt8(1) << bit)) != 0
                    if sawZero && isSet { return nil }
                    if isSet {
                        prefixLength += 1
                    } else {
                        sawZero = true
                    }
                }
            }
            return prefixLength
        }

        private static func isIPv6(_ value: String) -> Bool {
            var address = in6_addr()
            return value.withCString { inet_pton(AF_INET6, $0, &address) == 1 }
        }
    }

#endif
