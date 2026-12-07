// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreDomain

/// Progress states for an AFC-based installation or profile renewal.
public enum AFCTunnelInstallState: Sendable, Equatable {
    case validatingPairing
    case connecting
    case uploading(Double)
    case installing
    case renewingProfile
    case completed
    case failed(String)
}

/// Service contract implemented by the authorized Lockdown/Remote Pairing tunnel provider.
///
/// The provider must expose AFC file staging and `installation_proxy` operations through the
/// authenticated device tunnel. These are not public iOS client frameworks; keeping this transport
/// injectable avoids claiming that an ordinary app can call private device APIs directly.
public protocol AFCTunnelTransport: Sendable {
    func connect(host: String, pairingRecord: PairingFileRecord) async throws
    func startHeartbeat() async throws
    func uploadIPA(from localURL: URL, to remotePath: String) async throws
    func install(remotePath: String, bundleIdentifier: String) async throws
    func removeItem(at remotePath: String) async throws
    func renewProvisioningProfile(bundleIdentifier: String, profileData: Data) async throws
    func disconnect() async
}

/// Coordinates staging and installation over an already-authorized local pairing tunnel.
public struct AFCTunnelInstaller: Sendable {
    /// Loopback address of the authorized pairing tunnel (also used by the JIT debugger).
    public static let defaultHost = "10.7.0.1"
    /// Device-side staging directory for uploaded `.ipa` archives.
    public static let stagingDirectory = "/PublicStaging"

    private let transport: any AFCTunnelTransport
    private let host: String

    public init(transport: any AFCTunnelTransport, host: String = Self.defaultHost) {
        self.transport = transport
        self.host = host
    }

    public func installIPA(
        at archiveURL: URL,
        pairingData: Data,
        bundleIdentifier: String,
        progress: (@Sendable (AFCTunnelInstallState) -> Void)? = nil
    ) async throws {
        progress?(.validatingPairing)
        let pairing = try PairingFileValidator.validate(pairingData)
        guard archiveURL.isFileURL,
              archiveURL.pathExtension.lowercased() == "ipa",
              FileManager.default.fileExists(atPath: archiveURL.path),
              !bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw KagiError.invalidInput("Choose an existing IPA and provide its bundle identifier.")
        }

        progress?(.connecting)
        do {
            try await transport.connect(host: host, pairingRecord: pairing)
            try await transport.startHeartbeat()
            let remotePath = "\(Self.stagingDirectory)/\(UUID().uuidString).ipa"
            do {
                progress?(.uploading(0))
                try await transport.uploadIPA(from: archiveURL, to: remotePath)
                progress?(.uploading(1))
                progress?(.installing)
                try await transport.install(remotePath: remotePath, bundleIdentifier: bundleIdentifier)
                try? await transport.removeItem(at: remotePath)
                progress?(.completed)
                await transport.disconnect()
            } catch {
                try? await transport.removeItem(at: remotePath)
                throw error
            }
        } catch {
            progress?(.failed(error.localizedDescription))
            await transport.disconnect()
            throw error
        }
    }

    /// Renews an app's provisioning profile through the connected installation service.
    public func renewProfile(
        for bundleIdentifier: String,
        profileData: Data,
        pairingData: Data,
        progress: (@Sendable (AFCTunnelInstallState) -> Void)? = nil
    ) async throws {
        progress?(.validatingPairing)
        let pairing = try PairingFileValidator.validate(pairingData)
        guard !bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !profileData.isEmpty else {
            throw KagiError.invalidInput("A bundle identifier and provisioning profile are required.")
        }
        progress?(.connecting)
        do {
            try await transport.connect(host: host, pairingRecord: pairing)
            try await transport.startHeartbeat()
            progress?(.renewingProfile)
            try await transport.renewProvisioningProfile(bundleIdentifier: bundleIdentifier, profileData: profileData)
            progress?(.completed)
            await transport.disconnect()
        } catch {
            progress?(.failed(error.localizedDescription))
            await transport.disconnect()
            throw error
        }
    }
}

/// Pairing-tunnel operations required to request JIT for an installed app.
public protocol JITCommandTransport: Sendable {
    func startDebugServer(bundleIdentifier: String, pairingRecord: PairingFileRecord, host: String) async throws
    func enableProcessControl(bundleIdentifier: String, host: String) async throws
}
