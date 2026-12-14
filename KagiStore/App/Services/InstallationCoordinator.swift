// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreNetwork
import Storage
import UIKit

/// Selects the quickest on-device installer and keeps OTA serving alive after the handoff.
@MainActor
final class InstallationCoordinator {
    enum Route: String, Sendable {
        case afcPairingTunnel
        case localHTTPS
    }

    private let pairingFileStore: PairingFileStore
    private var localInstaller: LocalHTTPSInstaller?
    private var localStateTask: Task<Void, Never>?

    init(pairingFileStore: PairingFileStore) {
        self.pairingFileStore = pairingFileStore
    }

    func install(
        ipaURL: URL,
        bundleIdentifier: String,
        displayName: String,
        version: String
    ) async throws -> Route {
        if let pairingRecord = try? await pairingFileStore.latestRecord() {
            do {
                try await AFCTunnelInstaller(transport: AFCDeviceTransport()).installIPA(
                    at: ipaURL,
                    pairingData: pairingRecord.data,
                    bundleIdentifier: bundleIdentifier
                )
                return .afcPairingTunnel
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                await DiagnosticLogger.shared.record(
                    domain: .library,
                    operation: "install-handoff",
                    stage: "afc-fallback",
                    severity: .warning,
                    humanSummary: "The paired-device tunnel was unavailable; switching to local HTTPS installation.",
                    technicalDetail: error.localizedDescription
                )
            }
        } else {
            await DiagnosticLogger.shared.record(
                domain: .library,
                operation: "install-handoff",
                stage: "pairing-not-found",
                severity: .info,
                humanSummary: "No classic pairing record was found; using local HTTPS installation."
            )
        }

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
        guard await UIApplication.shared.open(session.installationURL, options: [:]) else {
            await installer.stop()
            throw KagiError.unavailable("iOS could not open the local installation prompt.")
        }
        localInstaller = installer
        localStateTask?.cancel()
        localStateTask = Task { @MainActor [weak self] in
            for await state in stateUpdates {
                if case .ipaServed = state {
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
