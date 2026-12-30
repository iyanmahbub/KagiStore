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
        // Pairing needs the explicit user-confirmed peer pin and a fresh
        // Bonjour locator. That action is owned by Device Center, not inferred
        // from the DeviceLink protocol's pairing-record parameter.
        throw DeviceLinkError.transportUnavailable
    }

    func disconnect() async {
        do {
            let controller = await makeController()
            try await controller.stop()
        } catch {
            // The caller can inspect state/diagnostics; disconnect is best effort.
        }
    }

    func installPackage(at url: URL) async throws {
        let controller = await makeController()
        try await controller.installPackage(at: url)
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
            return .unavailable(.noSupportedTransport, deviceUDID: nil, at: Date())
        }
    }

    func renewProfile(bundleIdentifier: String) async throws -> Date {
        throw DeviceLinkError.unsupportedCapability("provisioning-profile renewal")
    }

    private func makeController() async -> RemotePairingPacketTunnelController {
        await MainActor.run { RemotePairingPacketTunnelController() }
    }
}
