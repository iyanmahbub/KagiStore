//
//  PacketTunnelDeviceLink.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import KagiStoreKit

/// Host-process DeviceLink adapter for the embedded Packet Tunnel Provider.
/// It never treats a stored pairing record or a saved VPN profile as a live
/// session: readiness is read from the provider's authenticated status IPC.
actor PacketTunnelDeviceLink: DeviceLink {
    private let vault: CredentialVault

    init(vault: CredentialVault) {
        self.vault = vault
    }

    var state: DeviceLinkState {
        get async {
            do {
                let controller = await makeController()
                let deviceUDID = try await controller.activeDeviceUDID()
                guard try await controller.providerStatus() == "connected" else {
                    return .disconnected
                }
                return .ready(udid: deviceUDID)
            } catch {
                StoreLog.shared.capture(
                    error, category: "installation.device-link",
                    context: "Read authenticated Packet Tunnel state")
                return .disconnected
            }
        }
    }

    var capabilities: DeviceLinkCapabilities {
        get async {
            do {
                let controller = await makeController()
                return try await controller.providerCapabilities()
            } catch {
                StoreLog.shared.capture(
                    error, category: "installation.device-link",
                    context: "Read Packet Tunnel capabilities")
                return []
            }
        }
    }

    var diagnostics: DeviceLinkDiagnostics {
        get async {
            let currentState = await state
            switch currentState {
            case .ready(let udid):
                return DeviceLinkDiagnostics(
                    stage: .negotiation,
                    summary: "Authenticated Packet Tunnel session is active for \(udid).",
                    recovery: "Disconnect the provider before changing the selected pairing record.")
            case .failed(let detail):
                return DeviceLinkDiagnostics(
                    stage: .recovery, summary: detail,
                    recovery: "Reconnect from Device Center and verify the peer fingerprint.")
            case .disconnected, .verifyingPairing, .openingTunnel, .negotiatingServices:
                return DeviceLinkDiagnostics(
                    stage: .idle,
                    summary: "No authenticated Packet Tunnel session is active.",
                    recovery: "Connect to the saved RemotePairing device from Device Center.")
            }
        }
    }

    func connect(pairing: PairingRecord?) async throws {
        guard let pairing else { throw DeviceLinkError.pairingRequired }
        guard pairing.identityKind == .deviceIdentifier else {
            throw DeviceLinkError.pairingRequired
        }
        guard pairing.format == .remotePairing else {
            // Classic lockdown records are computer-generated host credentials.
            // They cannot be substituted for the iOS 27 self-pairing credential
            // or consumed by the RemotePairing Packet Tunnel.
            throw DeviceLinkError.unsupportedCapability(
                "Classic Lockdown transport is separate from the computer-free RemotePairing tunnel. Use an iOS 27 RemotePairing record for this connection path."
            )
        }

        let trustPin: RemotePairingPeerTrustPin
        do {
            trustPin = try RemotePairingPeerTrustStore(vault: vault)
                .load(deviceUDID: pairing.deviceUDID)
        } catch {
            StoreLog.shared.capture(
                error, category: "installation.pairing",
                context: "Load confirmed RemotePairing peer trust")
            throw DeviceLinkError.unauthenticated
        }

        let device: DiscoveredDevice
        do {
            // A Bonjour name is user-controlled display metadata and can be
            // duplicated or spoofed. Resolve only the advertisement whose
            // six-byte authTag verifies with this pairing record's peer altIRK.
            device = try await DeviceDiscoveryService().discover(
                pairingRecord: pairing,
                timeout: 8
            )
        } catch is CancellationError {
            throw DeviceLinkError.cancelled
        } catch let error as DeviceDiscoveryError {
            StoreLog.shared.capture(
                error, category: "installation.discovery",
                context: "Authenticate RemotePairing Bonjour advertisement")
            throw DeviceLinkError.deviceRejected(error.localizedDescription)
        } catch {
            StoreLog.shared.capture(
                error, category: "installation.discovery",
                context: "Discover RemotePairing device")
            throw DeviceLinkError.timedOut
        }

        do {
            let controller = await makeController()
            if let activeUDID = try? await controller.activeDeviceUDID(),
                activeUDID.caseInsensitiveCompare(pairing.deviceUDID) != .orderedSame
            {
                // A different device cannot reuse this single-provider slot.
                try await controller.stop()
            }
            // Always enter controller.start, even for the same UDID. It
            // compares the exact staged pairing record and confirmed peer pin
            // before reusing a live session; returning early here would skip
            // re-authentication after trust-pin rotation.
            try await controller.start(
                device: device,
                pairingRecord: pairing,
                trustPin: trustPin,
                vault: vault)
        } catch is CancellationError {
            throw DeviceLinkError.cancelled
        } catch {
            StoreLog.shared.capture(
                error, category: "installation.pairing",
                context: "Start authenticated Packet Tunnel")
            switch RemotePairingTransportFailure.code(for: error) {
            case .pairingRejected:
                throw DeviceLinkError.stalePairing
            case .peerIdentityMismatch, .peerAuthenticationFailed:
                throw DeviceLinkError.deviceRejected(
                    "The device identity could not be authenticated. No device operation was started.")
            case .protocolFailure:
                throw DeviceLinkError.deviceRejected(error.localizedDescription)
            case nil:
                if let linkError = error as? DeviceLinkError { throw linkError }
                throw DeviceLinkError.deviceRejected(error.localizedDescription)
            }
        }
    }

    func disconnect() async {
        do {
            let controller = await makeController()
            try await controller.stop()
        } catch {
            StoreLog.shared.capture(
                error, category: "installation.device-link",
                context: "Stop Packet Tunnel provider")
            // Disconnect remains best effort; the failure is visible in Diagnostics.
        }
    }

    func installPackage(at url: URL) async throws {
        let controller = await makeController()
        // Resolve the currently authenticated provider identity and pass it
        // through the controller's device-scoped operation gate. A generic
        // DeviceLink install must never bypass the same UDID binding used by
        // the explicit Pairing UI actions.
        do {
            let deviceUDID = try await controller.activeDeviceUDID()
            try await controller.installPackage(at: url, deviceUDID: deviceUDID)
        } catch {
            StoreLog.shared.capture(
                error, category: "installation.device-link",
                context: "Install package through Packet Tunnel")
            throw error
        }
    }

    func installedApps() async -> DeviceAppListing {
        do {
            let controller = await makeController()
            let deviceUDID = try await controller.activeDeviceUDID()
            guard try await controller.providerStatus() == "connected" else {
                return .unavailable(.unauthenticated, deviceUDID: deviceUDID, at: Date())
            }
            return await controller.installedApps(deviceUDID: deviceUDID)
        } catch {
            StoreLog.shared.capture(
                error, category: "installation.device-link",
                context: "List installed apps through Packet Tunnel")
            return .unavailable(.noSupportedTransport, deviceUDID: nil, at: Date())
        }
    }

    func archiveAppData(
        bundleIdentifier: String,
        access: AppDataAccess
    ) async throws -> URL {
        let controller = await makeController()
        let deviceUDID = try await controller.activeDeviceUDID()
        return try await controller.archiveAppData(
            bundleIdentifier: bundleIdentifier,
            access: access,
            deviceUDID: deviceUDID)
    }

    func restoreAppData(
        from archiveURL: URL,
        bundleIdentifier: String
    ) async throws {
        let controller = await makeController()
        let deviceUDID = try await controller.activeDeviceUDID()
        try await controller.restoreAppData(
            from: archiveURL,
            bundleIdentifier: bundleIdentifier,
            deviceUDID: deviceUDID)
    }

    func uninstallApplication(bundleIdentifier: String) async throws {
        let controller = await makeController()
        let deviceUDID = try await controller.activeDeviceUDID()
        try await controller.uninstallApplication(
            bundleIdentifier: bundleIdentifier,
            deviceUDID: deviceUDID)
    }

    func provisioningProfiles() async throws -> [RemotePairingProvisioningProfileSummary] {
        let controller = await makeController()
        let deviceUDID = try await controller.activeDeviceUDID()
        return try await controller.provisioningProfiles(deviceUDID: deviceUDID)
    }

    func installProvisioningProfile(_ data: Data) async throws {
        let controller = await makeController()
        let deviceUDID = try await controller.activeDeviceUDID()
        do {
            try await controller.installProvisioningProfile(
                data: data, deviceUDID: deviceUDID)
        } catch {
            StoreLog.shared.capture(
                error, category: "installation.device-link",
                context: "Install verified provisioning profile through Misagent")
            throw error
        }
    }

    func removeProvisioningProfile(identifier: String) async throws {
        let controller = await makeController()
        let deviceUDID = try await controller.activeDeviceUDID()
        try await controller.removeProvisioningProfile(
            identifier: identifier, deviceUDID: deviceUDID)
    }

    func renewProfile(bundleIdentifier: String) async throws -> Date {
        throw DeviceLinkError.unsupportedCapability(
            "profile renewal requires an Apple Developer Portal-issued profile")
    }

    private func makeController() async -> RemotePairingPacketTunnelController {
        await MainActor.run { RemotePairingPacketTunnelController() }
    }
}
