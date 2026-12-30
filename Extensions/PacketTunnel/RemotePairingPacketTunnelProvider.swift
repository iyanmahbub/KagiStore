//
//  RemotePairingPacketTunnelProvider.swift
//  KagiStorePacketTunnel
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import Network
import NetworkExtension
import KagiStoreKit

/// Owns NEPacketTunnelFlow and performs the authenticated RemotePairing →
/// CDTunnel → QUIC → RSD bootstrap inside the extension process.
final class RemotePairingPacketTunnelProvider: NEPacketTunnelProvider {
    private enum ConfigurationKey {
        static let deviceUDID = "deviceUDID"
        static let serviceName = "serviceName"
        static let serviceType = "serviceType"
        static let serviceDomain = "serviceDomain"
    }

    private enum ProviderError: LocalizedError {
        case missingConfiguration
        case invalidConfiguration
        case unavailableCredentials
        case duplicateStart

        var errorDescription: String? {
            switch self {
            case .missingConfiguration:
                return "The app did not provide a selected device connection configuration."
            case .invalidConfiguration:
                return "The device connection configuration is invalid."
            case .unavailableCredentials:
                return "The selected pairing record or confirmed peer trust pin is unavailable to the extension."
            case .duplicateStart:
                return "A device tunnel session is already starting or active."
            }
        }
    }

    private let stateLock = NSLock()
    private var activeSession: RemoteServiceDiscoveryDeviceSession?
    private var startInProgress = false
    private var startTask: Task<Void, Never>?

    override func startTunnel(
        options: [String: NSObject]?,
        completionHandler: @escaping (Error?) -> Void
    ) {
        stateLock.lock()
        guard !startInProgress, activeSession == nil else {
            stateLock.unlock()
            completionHandler(ProviderError.duplicateStart)
            return
        }
        startInProgress = true
        let task = Task { [weak self] in
            guard let self else {
                completionHandler(CancellationError())
                return
            }
            do {
                let session = try await openAuthenticatedSession()
                guard !Task.isCancelled else {
                    await session.close()
                    throw CancellationError()
                }
                stateLock.lock()
                let stillStarting = startInProgress
                if stillStarting {
                    activeSession = session
                    startInProgress = false
                    startTask = nil
                }
                stateLock.unlock()
                guard stillStarting else {
                    await session.close()
                    completionHandler(CancellationError())
                    return
                }
                completionHandler(nil)
            } catch {
                stateLock.lock()
                startInProgress = false
                startTask = nil
                stateLock.unlock()
                completionHandler(error)
            }
        }
        startTask = task
        stateLock.unlock()
    }

    override func stopTunnel(
        with reason: NEProviderStopReason,
        completionHandler: @escaping () -> Void
    ) {
        stateLock.lock()
        let session = activeSession
        let pendingStart = startTask
        activeSession = nil
        startTask = nil
        startInProgress = false
        stateLock.unlock()
        pendingStart?.cancel()
        Task {
            await session?.close()
            completionHandler()
        }
    }

    override func handleAppMessage(
        _ messageData: Data,
        completionHandler: ((Data?) -> Void)? = nil
    ) {
        // The host app can request status, but it cannot inject credentials,
        // peer keys, packets, or an unauthenticated "connected" assertion.
        let command = String(data: messageData, encoding: .utf8)
        guard command == "status.v1" else {
            completionHandler?(Data("unsupported-command".utf8))
            return
        }
        stateLock.lock()
        let active = activeSession != nil
        let starting = startInProgress
        stateLock.unlock()
        let status = active ? "connected" : (starting ? "connecting" : "disconnected")
        completionHandler?(Data("status.v1:\(status)".utf8))
    }

    private func openAuthenticatedSession() async throws -> RemoteServiceDiscoveryDeviceSession {
        guard let tunnelProtocol = protocolConfiguration as? NETunnelProviderProtocol,
            let configuration = tunnelProtocol.providerConfiguration
        else { throw ProviderError.missingConfiguration }

        guard let deviceUDID = configuration[ConfigurationKey.deviceUDID] as? String,
            let serviceName = configuration[ConfigurationKey.serviceName] as? String,
            let serviceType = configuration[ConfigurationKey.serviceType] as? String,
            let serviceDomain = configuration[ConfigurationKey.serviceDomain] as? String,
            !deviceUDID.isEmpty, !serviceName.isEmpty,
            serviceType == DeviceDiscoveryService.remotePairingServiceType,
            !serviceDomain.isEmpty,
            deviceUDID.utf8.count <= 160, serviceName.utf8.count <= 100,
            serviceDomain.utf8.count <= 120
        else { throw ProviderError.invalidConfiguration }

        let sharedStore: RemotePairingSharedCredentialStore
        do {
            sharedStore = try RemotePairingSharedCredentialStore()
        } catch {
            throw ProviderError.unavailableCredentials
        }

        let pairingRecord: PairingRecord
        do {
            pairingRecord = try sharedStore.loadPairingRecord(deviceUDID: deviceUDID)
            _ = try sharedStore.loadTrustPin(deviceUDID: deviceUDID)
        } catch {
            throw ProviderError.unavailableCredentials
        }

        let discovered = DiscoveredDevice(
            id: "\(serviceName)|\(serviceType)|\(serviceDomain)",
            serviceName: serviceName,
            serviceType: serviceType,
            domain: serviceDomain
        )
        let packetInterface = RemotePairingNetworkExtensionPacketInterface(flow: packetFlow)

        return try await RemotePairingDeviceSessionBootstrap.open(
            discoveredDevice: discovered,
            pairingRecord: pairingRecord,
            trustStore: sharedStore.trustStore(),
            packetInterface: packetInterface,
            configurePacketTunnel: { [weak self] info in
                guard let self else { throw CancellationError() }
                let settings = try RemotePairingNetworkExtensionSettings.make(from: info)
                try await withCheckedThrowingContinuation { continuation in
                    self.setTunnelNetworkSettings(settings) { error in
                        if let error {
                            continuation.resume(throwing: error)
                        } else {
                            continuation.resume(returning: ())
                        }
                    }
                }
            },
            rsdPeerIdentifier: UUID()
        )
    }
}
