//
//  RemotePairingPacketTunnelController.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import NetworkExtension
import KagiStoreKit

@MainActor
final class RemotePairingPacketTunnelController {
    enum ControllerError: LocalizedError {
        case missingHostBundleIdentifier
        case providerUnavailable
        case connectionTimedOut

        var errorDescription: String? {
            switch self {
            case .missingHostBundleIdentifier:
                return "KagiStore's bundle identifier is unavailable."
            case .providerUnavailable:
                return "The Packet Tunnel Provider configuration could not be loaded."
            case .connectionTimedOut:
                return "iOS did not report an authenticated Packet Tunnel connection before the timeout."
            }
        }
    }

    private let providerSuffix = ".packet-tunnel"

    func start(
        device: DiscoveredDevice,
        pairingRecord: PairingRecord,
        trustPin: RemotePairingPeerTrustPin,
        vault: CredentialVault
    ) async throws {
        guard let hostBundleID = Bundle.main.bundleIdentifier else {
            throw ControllerError.missingHostBundleIdentifier
        }
        guard device.serviceType == DeviceDiscoveryService.remotePairingServiceType,
            pairingRecord.deviceUDID.caseInsensitiveCompare(trustPin.deviceUDID) == .orderedSame
        else { throw RemotePairingSharedCredentialStore.StoreError.invalidPairingRecord }

        // Copy only the selected device credential and its user-confirmed peer
        // pin into the explicit shared Keychain access group. No secret enters
        // NETunnelProviderProtocol.providerConfiguration or App Group files.
        let localPin = try RemotePairingPeerTrustStore(vault: vault).load(deviceUDID: pairingRecord.deviceUDID)
        guard localPin == trustPin else {
            throw RemotePairingSharedCredentialStore.StoreError.invalidPairingRecord
        }
        let sharedStore = try RemotePairingSharedCredentialStore()
        try sharedStore.stage(pairingRecord: pairingRecord, trustPin: trustPin)

        let providerID = hostBundleID + providerSuffix
        let managers = try await Self.loadManagers()
        let manager = managers.first {
            ($0.protocolConfiguration as? NETunnelProviderProtocol)?
                .providerBundleIdentifier == providerID
        } ?? NETunnelProviderManager()

        let tunnelProtocol = NETunnelProviderProtocol()
        tunnelProtocol.providerBundleIdentifier = providerID
        tunnelProtocol.serverAddress = device.serviceName
        tunnelProtocol.providerConfiguration = [
            "deviceUDID": pairingRecord.deviceUDID,
            "serviceName": device.serviceName,
            "serviceType": device.serviceType,
            "serviceDomain": device.domain
        ]
        manager.protocolConfiguration = tunnelProtocol
        manager.localizedDescription = "KagiStore RemotePairing"
        manager.isEnabled = true

        try await Self.save(manager)
        try await Self.reload(manager)
        try manager.connection.startVPNTunnel()
        try await Self.waitUntilConnected(manager, timeout: 20)
    }

    func stop() async throws {
        let managers = try await Self.loadManagers()
        managers.first {
            ($0.protocolConfiguration as? NETunnelProviderProtocol)?
                .providerBundleIdentifier.hasSuffix(providerSuffix) == true
        }?.connection.stopVPNTunnel()
    }

    private static func waitUntilConnected(
        _ manager: NETunnelProviderManager,
        timeout: TimeInterval
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            switch manager.connection.status {
            case .connected:
                return
            case .invalid:
                throw ControllerError.providerUnavailable
            case .connecting, .reasserting, .disconnected, .disconnecting:
                try await Task.sleep(for: .milliseconds(500))
            @unknown default:
                try await Task.sleep(for: .milliseconds(500))
            }
        }
        throw ControllerError.connectionTimedOut
    }

    private static func loadManagers() async throws -> [NETunnelProviderManager] {
        try await withCheckedThrowingContinuation { continuation in
            NETunnelProviderManager.loadAllFromPreferences { managers, error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume(returning: managers ?? []) }
            }
        }
    }

    private static func save(_ manager: NETunnelProviderManager) async throws {
        try await withCheckedThrowingContinuation { continuation in
            manager.saveToPreferences { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume(returning: ()) }
            }
        }
    }

    private static func reload(_ manager: NETunnelProviderManager) async throws {
        try await withCheckedThrowingContinuation { continuation in
            manager.loadFromPreferences { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume(returning: ()) }
            }
        }
    }

}
