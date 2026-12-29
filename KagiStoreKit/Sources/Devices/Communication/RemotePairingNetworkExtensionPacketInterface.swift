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
    RemotePairingCDTunnelPacketInterface {

    public enum InterfaceError: Error, Equatable, Sendable {
        case closed
        case writeRejected
        case mismatchedProtocolMetadata
    }

    private let flow: NEPacketTunnelFlow
    private var pendingPackets: [Data] = []
    private var pendingRead: CheckedContinuation<Data?, Error>?
    private var isClosed = false
    private var readInFlight = false

    public init(flow: NEPacketTunnelFlow) {
        self.flow = flow
    }

    public func readPacket() async throws -> Data? {
        if !pendingPackets.isEmpty {
            return pendingPackets.removeFirst()
        }
        guard !isClosed else { return nil }
        guard pendingRead == nil else { throw InterfaceError.mismatchedProtocolMetadata }

        return try await withCheckedThrowingContinuation { continuation in
            pendingRead = continuation
            beginReadIfNeeded()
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
        let continuation = pendingRead
        pendingRead = nil
        continuation?.resume(returning: nil)
    }

    private func beginReadIfNeeded() {
        guard !isClosed, !readInFlight, pendingRead != nil else { return }
        readInFlight = true
        flow.readPackets { [weak self] packets, protocolNumbers in
            Task { await self?.consume(packets: packets, protocols: protocolNumbers) }
        }
    }

    private func consume(packets: [Data], protocols: [NSNumber]) {
        readInFlight = false
        guard !isClosed else { return }

        guard packets.count == protocols.count else {
            let continuation = pendingRead
            pendingRead = nil
            continuation?.resume(throwing: InterfaceError.mismatchedProtocolMetadata)
            return
        }

        for (packet, number) in zip(packets, protocols)
        where number.intValue == AF_INET6 {
            pendingPackets.append(packet)
        }

        if let continuation = pendingRead {
            if !pendingPackets.isEmpty {
                pendingRead = nil
                continuation.resume(returning: pendingPackets.removeFirst())
            } else {
                // Non-IPv6 packets are intentionally discarded; keep waiting
                // for the next IPv6 packet rather than leaking another family.
                beginReadIfNeeded()
            }
        }
    }
}
#endif
