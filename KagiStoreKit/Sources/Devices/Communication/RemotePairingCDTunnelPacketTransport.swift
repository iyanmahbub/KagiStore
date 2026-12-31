//
//  RemotePairingCDTunnelPacketTransport.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import Foundation

/// A validated IPv6 packet header summary. IPv6 jumbograms are intentionally
/// rejected until an explicit Jumbo Payload option implementation exists.
public struct RemotePairingIPv6PacketMetadata: Equatable, Sendable {
    public let payloadByteCount: Int
    public let hopLimit: UInt8
    public let nextHeader: UInt8
}

/// Validates complete IPv6 packets before they cross the CDTunnel boundary.
public enum RemotePairingIPv6PacketValidator {
    public enum PacketError: Error, Equatable, Sendable {
        case packetTooShort
        case unsupportedIPVersion
        case unsupportedJumbogram
        case payloadLengthMismatch
        case packetExceedsMTU
    }

    public static let headerByteCount = 40

    public static func validate(_ packet: Data, maximumTransmissionUnit mtu: Int) throws
        -> RemotePairingIPv6PacketMetadata
    {
        guard mtu >= 1_280 else { throw PacketError.packetExceedsMTU }
        guard packet.count >= headerByteCount else { throw PacketError.packetTooShort }
        guard packet[packet.startIndex] >> 4 == 6 else {
            throw PacketError.unsupportedIPVersion
        }

        let payloadLength =
            (Int(packet[packet.startIndex + 4]) << 8)
            | Int(packet[packet.startIndex + 5])
        guard payloadLength != 0 else { throw PacketError.unsupportedJumbogram }
        guard payloadLength == packet.count - headerByteCount else {
            throw PacketError.payloadLengthMismatch
        }
        guard packet.count <= mtu else { throw PacketError.packetExceedsMTU }

        return RemotePairingIPv6PacketMetadata(
            payloadByteCount: payloadLength,
            hopLimit: packet[packet.startIndex + 7],
            nextHeader: packet[packet.startIndex + 6]
        )
    }
}

/// Packet-oriented transport contract. Implementations must preserve datagram
/// boundaries; a reliable byte stream is not a conforming packet transport.
public protocol RemotePairingCDTunnelPacketTransport: Sendable {
    func sendPacket(_ packet: Data) async throws
    func receivePacket() async throws -> Data?
    func close() async
}

/// Host packet-interface contract (for example, a platform TUN/NetworkExtension
/// adapter). One read or write represents exactly one complete IP packet.
public protocol RemotePairingCDTunnelPacketInterface: Sendable {
    func readPacket() async throws -> Data?
    func writePacket(_ packet: Data) async throws
    func close() async
}

/// Owns both packet-forwarding directions and their shared cancellation lifecycle.
/// It deliberately requires a datagram-capable transport and does not adapt
/// RemotePairingPSKTunnel's TLS byte stream into invented packet boundaries.
public actor RemotePairingCDTunnelPacketBridge {
    public enum BridgeState: Equatable, Sendable {
        case idle
        case running
        case stopped
        case failed(String)
    }

    public enum BridgeError: Error, Equatable, Sendable {
        case alreadyStarted
        case invalidMTU
    }

    private let transport: any RemotePairingCDTunnelPacketTransport
    private let packetInterface: any RemotePairingCDTunnelPacketInterface
    private let maximumTransmissionUnit: Int
    private var storedState: BridgeState = .idle
    private var hostToDeviceTask: Task<Void, Never>?
    private var deviceToHostTask: Task<Void, Never>?

    public init(
        transport: any RemotePairingCDTunnelPacketTransport,
        packetInterface: any RemotePairingCDTunnelPacketInterface,
        maximumTransmissionUnit: Int
    ) throws {
        guard (1_280...65_535).contains(maximumTransmissionUnit) else {
            throw BridgeError.invalidMTU
        }
        self.transport = transport
        self.packetInterface = packetInterface
        self.maximumTransmissionUnit = maximumTransmissionUnit
    }

    public var state: BridgeState { storedState }

    public func start() throws {
        guard storedState == .idle else { throw BridgeError.alreadyStarted }
        storedState = .running
        hostToDeviceTask = Task { [weak self] in
            guard let self else { return }
            await self.forwardHostPackets()
        }
        deviceToHostTask = Task { [weak self] in
            guard let self else { return }
            await self.forwardDevicePackets()
        }
    }

    public func stop() async {
        guard storedState == .running || storedState == .idle else { return }
        storedState = .stopped
        hostToDeviceTask?.cancel()
        deviceToHostTask?.cancel()
        hostToDeviceTask = nil
        deviceToHostTask = nil
        await transport.close()
        await packetInterface.close()
    }

    private func forwardHostPackets() async {
        do {
            while !Task.isCancelled {
                guard let packet = try await packetInterface.readPacket() else {
                    await terminateNormally()
                    return
                }
                _ = try RemotePairingIPv6PacketValidator.validate(
                    packet, maximumTransmissionUnit: maximumTransmissionUnit)
                try await transport.sendPacket(packet)
            }
        } catch is CancellationError {
            return
        } catch {
            await terminate(with: error)
        }
    }

    private func forwardDevicePackets() async {
        do {
            while !Task.isCancelled {
                guard let packet = try await transport.receivePacket() else {
                    await terminateNormally()
                    return
                }
                _ = try RemotePairingIPv6PacketValidator.validate(
                    packet, maximumTransmissionUnit: maximumTransmissionUnit)
                try await packetInterface.writePacket(packet)
            }
        } catch is CancellationError {
            return
        } catch {
            await terminate(with: error)
        }
    }

    private func terminateNormally() async {
        guard storedState == .running else { return }
        storedState = .stopped
        hostToDeviceTask?.cancel()
        deviceToHostTask?.cancel()
        hostToDeviceTask = nil
        deviceToHostTask = nil
        await transport.close()
        await packetInterface.close()
    }

    private func terminate(with error: Error) async {
        guard storedState == .running else { return }
        storedState = .failed(String(describing: error))
        hostToDeviceTask?.cancel()
        deviceToHostTask?.cancel()
        hostToDeviceTask = nil
        deviceToHostTask = nil
        await transport.close()
        await packetInterface.close()
    }
}

/// Activation boundary for a complete host packet route. Implementations must
/// configure the host interface from the negotiated CDTunnel parameters and
/// prove that a packet-preserving carrier is ready before returning.
public protocol RemotePairingCDTunnelPacketRoute: Sendable {
    func activate(using info: RemotePairingCDTunnelInfo) async throws
    func isActive() async -> Bool
    func close() async
}

/// The bridge can become an active route only after its MTU is reconciled with
/// the authenticated CDTunnel handshake. Its injected transport must already
/// be a real packet-preserving carrier; a TLS byte stream is not accepted here.
extension RemotePairingCDTunnelPacketBridge: RemotePairingCDTunnelPacketRoute {
    public func activate(using info: RemotePairingCDTunnelInfo) async throws {
        guard maximumTransmissionUnit <= info.clientMTU else {
            throw BridgeError.invalidMTU
        }
        try start()
    }

    public func isActive() async -> Bool {
        storedState == .running
    }

    public func close() async {
        await stop()
    }
}
