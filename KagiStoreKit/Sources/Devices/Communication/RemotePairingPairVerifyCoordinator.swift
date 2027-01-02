//
//  RemotePairingPairVerifyCoordinator.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
#if canImport(Network)
    @preconcurrency import Network

    /// The live control channel and mutually verified Pair-Verify session.
    /// The channel is retained because createListener and later control messages
    /// use the same encrypted RPPairing connection.
    public final class RemotePairingVerifiedControlSession: @unchecked Sendable {
        public let channel: RemotePairingTCPControlChannel
        public let pairVerifySession: RemotePairingPairVerifySession
        public let controlHost: NWEndpoint.Host

        fileprivate init(
            channel: RemotePairingTCPControlChannel,
            pairVerifySession: RemotePairingPairVerifySession,
            controlHost: NWEndpoint.Host
        ) {
            self.channel = channel
            self.pairVerifySession = pairVerifySession
            self.controlHost = controlHost
        }

        public func close() { channel.cancel() }
    }

    /// Runs the live RPPairing handshake and verifyManualPairing exchange using
    /// a user-confirmed peer key from RemotePairingPeerTrustStore.
    public enum RemotePairingPairVerifyCoordinator {
        public enum CoordinatorError: Error, Equatable, Sendable {
            case invalidTimeout
            case invalidHandshake
            case invalidPairingEvent
            case missingResolvedRemoteHost
            case timedOut
        }

        public static func verify(
            endpoint: NWEndpoint,
            pairingRecord: PairingRecord,
            trustStore: RemotePairingPeerTrustStore,
            timeout: TimeInterval = 12
        ) async throws -> RemotePairingVerifiedControlSession {
            guard timeout.isFinite, timeout > 0, timeout <= 30 else {
                throw CoordinatorError.invalidTimeout
            }
            let credential = try trustStore.credential(for: pairingRecord)
            let pairVerify = RemotePairingPairVerifySession(credential: credential)
            let channel = RemotePairingTCPControlChannel(endpoint: endpoint)
            do {
                try await withTimeout(timeout, channel: channel) {
                    try await withCheckedThrowingContinuation { continuation in
                        channel.connect(timeout: timeout) { continuation.resume(with: $0) }
                    }
                }
                try await withTimeout(timeout, channel: channel) {
                    try await withCheckedThrowingContinuation { continuation in
                        channel.sendHandshake(attemptPairVerify: true) {
                            continuation.resume(with: $0)
                        }
                    }
                }
                let handshake = try await receiveEnvelope(timeout: timeout, channel: channel)
                guard let peerHandshake = handshake.handshake,
                    peerHandshake.wireProtocolVersion != nil
                else { throw CoordinatorError.invalidHandshake }

                let state1 = try pairVerify.begin()
                try await sendPairingData(
                    state1, startNewSession: true, timeout: timeout, channel: channel
                )
                let state2Envelope = try await receiveEnvelope(timeout: timeout, channel: channel)
                guard let state2 = state2Envelope.pairingData,
                    state2.kind == "verifyManualPairing"
                else { throw CoordinatorError.invalidPairingEvent }
                guard let state3 = try pairVerify.receiveDeviceMessage(state2.bytes) else {
                    throw CoordinatorError.invalidPairingEvent
                }
                try await sendPairingData(
                    state3, startNewSession: false, timeout: timeout, channel: channel
                )
                let state4Envelope = try await receiveEnvelope(timeout: timeout, channel: channel)
                guard let state4 = state4Envelope.pairingData,
                    state4.kind == "verifyManualPairing",
                    try pairVerify.receiveDeviceMessage(state4.bytes) == nil,
                    pairVerify.state == .verified
                else { throw CoordinatorError.invalidPairingEvent }

                guard let host = channel.connectedRemoteHost else {
                    throw CoordinatorError.missingResolvedRemoteHost
                }
                return RemotePairingVerifiedControlSession(
                    channel: channel,
                    pairVerifySession: pairVerify,
                    controlHost: host
                )
            } catch {
                channel.cancel()
                throw error
            }
        }

        private static func sendPairingData(
            _ data: Data,
            startNewSession: Bool,
            timeout: TimeInterval,
            channel: RemotePairingTCPControlChannel
        ) async throws {
            try await withTimeout(timeout, channel: channel) {
                try await withCheckedThrowingContinuation { continuation in
                    channel.sendPairingData(
                        data,
                        startNewSession: startNewSession
                    ) { continuation.resume(with: $0) }
                }
            }
        }

        private static func receiveEnvelope(
            timeout: TimeInterval,
            channel: RemotePairingTCPControlChannel
        ) async throws -> RemotePairingEnvelope {
            try await withTimeout(timeout, channel: channel) {
                try await withCheckedThrowingContinuation { continuation in
                    channel.receiveNext { continuation.resume(with: $0) }
                }
            }
        }

        private static func withTimeout<T: Sendable>(
            _ timeout: TimeInterval,
            channel: RemotePairingTCPControlChannel,
            operation: @escaping @Sendable () async throws -> T
        ) async throws -> T {
            try await withThrowingTaskGroup(of: T.self) { group in
                group.addTask { try await operation() }
                group.addTask {
                    try await Task.sleep(for: .seconds(timeout))
                    throw CoordinatorError.timedOut
                }
                do {
                    guard let value = try await group.next() else {
                        throw CoordinatorError.timedOut
                    }
                    group.cancelAll()
                    return value
                } catch {
                    channel.cancel()
                    group.cancelAll()
                    throw error
                }
            }
        }
    }
#endif
