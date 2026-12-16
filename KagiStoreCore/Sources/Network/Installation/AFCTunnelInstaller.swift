// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import Signing
import Storage

/// Progress states for an AFC-based installation or profile renewal.
public struct AFCTunnelProfileRenewal: Sendable, Equatable {
    public let bundleIdentifier: String
    public let profileData: Data

    public init(bundleIdentifier: String, profileData: Data) {
        self.bundleIdentifier = bundleIdentifier
        self.profileData = profileData
    }
}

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
    public static let defaultHost = "10.7.1.1"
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
        await DiagnosticLogger.shared.record(
            domain: .games,
            operation: "device-tunnel-install",
            stage: "pairing-validation-started",
            severity: .trace,
            humanSummary: "Validating the authorized pairing record."
        )
        progress?(.validatingPairing)
        let pairing = try PairingFileValidator.validate(pairingData)
        await DiagnosticLogger.shared.record(
            domain: .games,
            operation: "device-tunnel-install",
            stage: "pairing-validated",
            severity: .info,
            humanSummary: "Pairing record validation completed."
        )
        guard archiveURL.isFileURL,
              archiveURL.pathExtension.lowercased() == "ipa",
              FileManager.default.fileExists(atPath: archiveURL.path),
              !bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw KagiError.invalidInput("Choose an existing IPA and provide its bundle identifier.")
        }
        let audit = try SignedArchiveAuditor().audit(archiveURL: archiveURL, requireSignedArtifact: true)
        await DiagnosticLogger.shared.record(
            domain: .games,
            operation: "device-tunnel-install",
            stage: "archive-audited",
            severity: .info,
            humanSummary: "Package signature and install readiness audit completed.",
            state: ["bundleIdentifier": audit.bundleIdentifier]
        )
        try Task.checkCancellation()
        guard audit.isInstallReady,
              audit.bundleIdentifier.caseInsensitiveCompare(bundleIdentifier) == .orderedSame else {
            let finding = audit.findings.first(where: { $0.severity == .error })?.message
                ?? "The IPA bundle identifier does not match the requested app."
            throw KagiError.invalidInput("The IPA is not ready to install: \(finding)")
        }

        try await connectUploadAndInstall(
            pairing: pairing,
            archiveURL: archiveURL,
            bundleIdentifier: bundleIdentifier,
            progress: progress
        )
    }

    private func connectUploadAndInstall(
        pairing: PairingFileRecord,
        archiveURL: URL,
        bundleIdentifier: String,
        progress: (@Sendable (AFCTunnelInstallState) -> Void)?
    ) async throws {
        var currentStage = "device-tunnel-connection"
        progress?(.connecting)
        do {
            try await transport.connect(host: host, pairingRecord: pairing)
            try Task.checkCancellation()
            currentStage = "archive-upload"
            try await transport.startHeartbeat()
            try Task.checkCancellation()
            let remotePath = "\(Self.stagingDirectory)/\(UUID().uuidString).ipa"
            do {
                progress?(.uploading(0))
                try await transport.uploadIPA(from: archiveURL, to: remotePath)
                try Task.checkCancellation()
                currentStage = "device-installation"
                progress?(.uploading(1))
                progress?(.installing)
                try await transport.install(remotePath: remotePath, bundleIdentifier: bundleIdentifier)
                try Task.checkCancellation()
                try? await transport.removeItem(at: remotePath)
                progress?(.completed)
                await DiagnosticLogger.shared.record(
                    domain: .games,
                    operation: "device-tunnel-install",
                    stage: "completed",
                    severity: .info,
                    humanSummary: "Application was installed over the authorized device tunnel."
                )
                await transport.disconnect()
            } catch {
                try? await transport.removeItem(at: remotePath)
                throw error
            }
        } catch {
            let cancelled = Task.isCancelled || Self.isCancellation(error)
            if !cancelled {
                let nsError = error as NSError
                await DiagnosticLogger.shared.record(
                    domain: .games,
                    operation: "device-tunnel-install",
                    stage: "failed",
                    severity: .error,
                    errorCode: "\(nsError.domain):\(nsError.code)",
                    humanSummary: "Device tunnel installation failed during \(currentStage).",
                    technicalDetail: error.localizedDescription,
                    state: ["failedStage": currentStage]
                )
                progress?(.failed(error.localizedDescription))
            }
            await transport.disconnect()
            if cancelled { throw CancellationError() }
            throw error
        }
    }

    private static func isCancellation(_ error: any Error) -> Bool {
        if error is CancellationError { return true }
        if (error as? URLError)?.code == .cancelled { return true }
        let nsError = error as NSError
        return nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled
    }

    /// Renews one app's profile through the connected installation service.
    public func renewProfile(
        for bundleIdentifier: String,
        profileData: Data,
        pairingData: Data,
        progress: (@Sendable (AFCTunnelInstallState) -> Void)? = nil
    ) async throws {
        try await renewProfiles(
            [AFCTunnelProfileRenewal(bundleIdentifier: bundleIdentifier, profileData: profileData)],
            pairingData: pairingData,
            progress: progress
        )
    }

    /// Installs replacement profiles in one trusted session. No IPA upload or app reinstall occurs.
    public func renewProfiles(
        _ profiles: [AFCTunnelProfileRenewal],
        pairingData: Data,
        progress: (@Sendable (AFCTunnelInstallState) -> Void)? = nil
    ) async throws {
        progress?(.validatingPairing)
        let pairing = try PairingFileValidator.validate(pairingData)
        let normalizedProfiles = profiles.map {
            AFCTunnelProfileRenewal(
                bundleIdentifier: $0.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines),
                profileData: $0.profileData
            )
        }
        let bundleIdentifiers = normalizedProfiles.map(\.bundleIdentifier)
        guard !normalizedProfiles.isEmpty,
              bundleIdentifiers.allSatisfy({ !$0.isEmpty }),
              Set(bundleIdentifiers).count == bundleIdentifiers.count,
              normalizedProfiles.allSatisfy({ profile in
                  !profile.profileData.isEmpty && profile.profileData.count <= 32 * 1_024 * 1_024
              }) else {
            throw KagiError.invalidInput("Provide unique bundle identifiers and non-empty profiles up to 32 MiB each.")
        }
        progress?(.connecting)
        do {
            try await transport.connect(host: host, pairingRecord: pairing)
            try await transport.startHeartbeat()
            for profile in normalizedProfiles {
                progress?(.renewingProfile)
                try await transport.renewProvisioningProfile(
                    bundleIdentifier: profile.bundleIdentifier,
                    profileData: profile.profileData
                )
            }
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
