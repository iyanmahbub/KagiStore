// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreNetwork
import Storage
import UIKit

/// Selects the quickest on-device installer and keeps OTA serving alive after the handoff.
@MainActor
final class InstallationCoordinator {
    /// Identifies a delivery/handoff route; it is not independently confirmed install completion.
    enum Route: String, Sendable {
        case afcPairingTunnel
        case localHTTPS
    }

    private let pairingFileStore: PairingFileStore
    private var localInstaller: LocalHTTPSInstaller?
    private var localStateTask: Task<Void, Never>?
    private var installOperationActive = false

    init(pairingFileStore: PairingFileStore) {
        self.pairingFileStore = pairingFileStore
    }

    func install(
        ipaURL: URL,
        bundleIdentifier: String,
        displayName: String,
        version: String
    ) async throws -> Route {
        guard !installOperationActive, localInstaller == nil else {
            throw KagiError.unavailable("An installation handoff is already active.")
        }
        installOperationActive = true
        defer { installOperationActive = false }
        try Task.checkCancellation()

        if let pairingRecord = try? await pairingFileStore.latestRecord() {
            return try await Self.runAFCThenHTTPS(
                afcAttempt: {
                    try await AFCTunnelInstaller(transport: AFCDeviceTransport()).installIPA(
                        at: ipaURL,
                        pairingData: pairingRecord.data,
                        bundleIdentifier: bundleIdentifier
                    )
                },
                httpsAttempt: {
                    _ = try await self.startHTTPSHandoff(
                        ipaURL: ipaURL,
                        bundleIdentifier: bundleIdentifier,
                        displayName: displayName,
                        version: version
                    )
                },
                onAFCFailure: { detail in
                    await DiagnosticLogger.shared.record(
                        domain: .library,
                        operation: "install-handoff",
                        stage: "afc-fallback",
                        severity: .warning,
                        humanSummary: "The paired-device tunnel was unavailable; "
                            + "switching to local HTTPS installation.",
                        technicalDetail: detail
                    )
                }
            )
        }

        await DiagnosticLogger.shared.record(
            domain: .library,
            operation: "install-handoff",
            stage: "pairing-not-found",
            severity: .info,
            humanSummary: "No classic pairing record was found; using local HTTPS installation."
        )
        try Task.checkCancellation()
        return try await startHTTPSHandoff(
            ipaURL: ipaURL,
            bundleIdentifier: bundleIdentifier,
            displayName: displayName,
            version: version
        )
    }

    /// Testable route policy: cancellation is terminal; only an ordinary preferred-route failure
    /// reaches fallback, and a fallback failure is propagated rather than reported as success.
    static func runAFCThenHTTPS(
        afcAttempt: @MainActor () async throws -> Void,
        httpsAttempt: @MainActor () async throws -> Void,
        onAFCFailure: @MainActor (String) async -> Void = { _ in }
    ) async throws -> Route {
        try Task.checkCancellation()
        do {
            try await afcAttempt()
            return .afcPairingTunnel
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            if (error as? URLError)?.code == .cancelled {
                throw CancellationError()
            }
            await onAFCFailure(error.localizedDescription)
        }

        try Task.checkCancellation()
        try await httpsAttempt()
        return .localHTTPS
    }

    private func startHTTPSHandoff(
        ipaURL: URL,
        bundleIdentifier: String,
        displayName: String,
        version: String
    ) async throws -> Route {
        try Task.checkCancellation()
        let installer = LocalHTTPSInstaller()
        let stateUpdates = await installer.stateUpdates()
        let session = try await installer.start(
            ipaURL: ipaURL,
            metadata: LocalInstallManifestMetadata(
                bundleIdentifier: bundleIdentifier,
                displayName: displayName,
                version: version
            ),
            advertisedHost: LoopbackHTTPSHost.localHost,
            customEntitlementsAvailable: true
        )
        localInstaller = installer
        do {
            try Task.checkCancellation()
            let didOpenInstallationPrompt = await UIApplication.shared.open(session.installationURL, options: [:])
            guard !Task.isCancelled else { throw CancellationError() }
            guard didOpenInstallationPrompt else {
                throw KagiError.unavailable("iOS could not open the local installation prompt.")
            }
        } catch {
            if localInstaller === installer { localInstaller = nil }
            await installer.stop()
            throw error
        }

        localStateTask?.cancel()
        localStateTask = Task { @MainActor [weak self] in
            for await state in stateUpdates {
                if case .ipaServed = state {
                    // The IPA was delivered, not confirmed installed. Keep the state distinction explicit.
                    await self?.stopLocalHTTPS()
                    return
                }
            }
        }
        await DiagnosticLogger.shared.record(
            domain: .library,
            operation: "install-handoff",
            stage: "ota-prompt-opened",
            severity: .info,
            humanSummary: "The iOS installation prompt was opened from the local HTTPS manifest."
        )
        return .localHTTPS
    }

    /// Best-effort launch; apps without a registered URL scheme cannot be opened this way.
    func openApp(bundleIdentifier: String) async -> Bool {
        guard let url = URL(string: "\(bundleIdentifier)://") else { return false }
        return await UIApplication.shared.open(url, options: [:])
    }

    func stopLocalHTTPS() async {
        localStateTask?.cancel()
        localStateTask = nil
        await localInstaller?.stop()
        localInstaller = nil
    }
}
