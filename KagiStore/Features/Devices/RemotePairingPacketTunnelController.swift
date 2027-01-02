//
//  RemotePairingPacketTunnelController.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import CryptoKit
import Foundation
import NetworkExtension
import KagiStoreKit

/// Transfers the NetworkExtension manager collection across its legacy callback boundary.
/// The managers are only consumed by the main-actor controller after this handoff.
private final class TunnelProviderManagerSnapshot: @unchecked Sendable {
    let managers: [NETunnelProviderManager]
    init(_ managers: [NETunnelProviderManager]) { self.managers = managers }
}

private final class ProviderMessageContinuation: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<RemotePairingProviderResponse, Error>?

    init(_ continuation: CheckedContinuation<RemotePairingProviderResponse, Error>) {
        self.continuation = continuation
    }

    func finish(_ result: Result<RemotePairingProviderResponse, Error>) {
        let pending = lock.withLock { () -> CheckedContinuation<RemotePairingProviderResponse, Error>? in
            defer { continuation = nil }
            return continuation
        }
        pending?.resume(with: result)
    }
}

@MainActor
final class RemotePairingPacketTunnelController {
    enum ControllerError: LocalizedError {
        case missingHostBundleIdentifier
        case providerUnavailable
        case connectionTimedOut
        case deviceMismatch
        case connectionAlreadyStarting

        var errorDescription: String? {
            switch self {
            case .missingHostBundleIdentifier:
                return "KagiStore's bundle identifier is unavailable."
            case .providerUnavailable:
                return "The Packet Tunnel Provider configuration could not be loaded."
            case .connectionTimedOut:
                return "iOS did not report an authenticated Packet Tunnel connection before the timeout."
            case .deviceMismatch:
                return "The active Packet Tunnel belongs to a different device; the requested operation was not sent."
            case .connectionAlreadyStarting:
                return "A connection attempt for this paired device is already in progress. Wait for it to finish before retrying."
            }
        }
    }

    static var providerExtensionIsEmbedded: Bool {
        guard let plugins = Bundle.main.builtInPlugInsURL else { return false }
        let providerURL = plugins.appendingPathComponent(
            "KagiStorePacketTunnel.appex", isDirectory: true
        )
        return Bundle(url: providerURL) != nil
    }

    private let providerSuffix = ".packet-tunnel"

    /// Cancellation may be requested both by the task cancellation handler and
    /// by the install task's catch path. All controller instances share this
    /// main-actor registry so only one provider cancellation/stop sequence can
    /// own a given operation ID at a time.
    private static var cancellationTasks: [UUID: Task<Bool, Never>] = [:]
    /// Prevents overlapping provider configuration and credential staging for
    /// one device while this async main-actor method is suspended.
    private static var startsInProgress: Set<String> = []

    func start(
        device: DiscoveredDevice,
        pairingRecord: PairingRecord,
        trustPin: RemotePairingPeerTrustPin,
        vault: CredentialVault
    ) async throws {
        guard let hostBundleID = Bundle.main.bundleIdentifier else {
            throw ControllerError.missingHostBundleIdentifier
        }
        guard pairingRecord.format == .remotePairing,
            pairingRecord.identityKind == .deviceIdentifier,
            pairingRecord.deviceUDID.caseInsensitiveCompare(trustPin.deviceUDID) == .orderedSame,
            let pairedPeerIdentifier = pairingRecord.remotePairingPeerIdentifier,
            pairedPeerIdentifier == trustPin.peerIdentifier,
            device.matchesPairingRecord(pairingRecord)
        else { throw ControllerError.deviceMismatch }

        let startKey = pairingRecord.deviceUDID.lowercased()
        guard Self.startsInProgress.insert(startKey).inserted else {
            throw ControllerError.connectionAlreadyStarting
        }
        defer { Self.startsInProgress.remove(startKey) }

        // Copy only the selected device credential and its user-confirmed peer
        // pin into the explicit shared Keychain access group. No secret enters
        // NETunnelProviderProtocol.providerConfiguration or App Group files.
        let localPin = try RemotePairingPeerTrustStore(vault: vault).load(deviceUDID: pairingRecord.deviceUDID)
        guard localPin == trustPin else {
            throw RemotePairingSharedCredentialStore.StoreError.invalidPairingRecord
        }
        let sharedStore = try RemotePairingSharedCredentialStore()
        let previousRecord = try? sharedStore.loadPairingRecord(
            deviceUDID: pairingRecord.deviceUDID)
        let previousPin = try? sharedStore.loadTrustPin(
            deviceUDID: pairingRecord.deviceUDID)

        let providerID = hostBundleID + providerSuffix
        let existingManagers = try await Self.loadManagers()
        if let existing = existingManagers.first(where: {
            ($0.protocolConfiguration as? NETunnelProviderProtocol)?
                .providerBundleIdentifier == providerID
        }) {
            switch existing.connection.status {
            case .connected:
                let activeUDID =
                    (existing.protocolConfiguration as? NETunnelProviderProtocol)?
                    .providerConfiguration?["deviceUDID"] as? String
                if activeUDID?.caseInsensitiveCompare(pairingRecord.deviceUDID) == .orderedSame,
                    let activeSession = existing.connection as? NETunnelProviderSession,
                    let status = try? await Self.send(
                        RemotePairingProviderRequest(operation: .status),
                        through: activeSession),
                    status.succeeded, status.state == "connected",
                    (try? sharedStore.loadPairingRecord(
                        deviceUDID: pairingRecord.deviceUDID)) == pairingRecord,
                    (try? sharedStore.loadTrustPin(
                        deviceUDID: pairingRecord.deviceUDID)) == trustPin
                {
                    // Reuse only when the live provider and the exact staged
                    // host record + peer pin still match the user's current
                    // trust decision. A rotated/replaced pin forces re-auth.
                    return
                }
                try await stop()
            case .connecting, .reasserting, .disconnecting:
                // A previous provider may still be opening or tearing down.
                // Wait for it to stop before replacing the shared credential.
                try await stop()
            case .disconnected, .invalid:
                break
            @unknown default:
                try await stop()
            }
        }

        try sharedStore.stage(pairingRecord: pairingRecord, trustPin: trustPin)

        do {
            let managers = try await Self.loadManagers()
            let manager =
                managers.first {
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
                "serviceDomain": device.domain,
                "peerIdentifier": trustPin.peerIdentifier,
            ]
            manager.protocolConfiguration = tunnelProtocol
            manager.localizedDescription = "KagiStore RemotePairing"
            manager.isEnabled = true

            try await Self.save(manager)
            try await Self.reload(manager)
            try await startProviderWithRetry(manager, deviceUDID: pairingRecord.deviceUDID)
        } catch {
            // A failed start must not leave the newly staged secret active for
            // a provider that may be retried later with stale configuration.
            // Stop first; only restore/remove credentials after teardown is
            // confirmed so a live extension never loses the identity it uses.
            do {
                try await stop()
                if let previousRecord, let previousPin {
                    try sharedStore.stage(
                        pairingRecord: previousRecord,
                        trustPin: previousPin)
                } else {
                    try sharedStore.remove(deviceUDID: pairingRecord.deviceUDID)
                }
            } catch {
                // Preserve credentials if provider shutdown cannot be proven.
                // The next explicit start will reconcile the provider first.
            }
            throw error
        }
    }

    func installPackage(
        at sourceURL: URL,
        deviceUDID: String,
        operationID: UUID = UUID(),
        bundleIdentifier: String? = nil,
        expectedSHA256: String? = nil,
        progress: (@Sendable (Double, String?) -> Void)? = nil
    ) async throws {
        guard sourceURL.pathExtension.lowercased() == "ipa" else {
            throw NSError(
                domain: "KagiStore.RemotePairingProvider",
                code: 4,
                userInfo: [NSLocalizedDescriptionKey: "Select an IPA package to install."]
            )
        }
        let manager = try await activeManager(for: deviceUDID)
        guard manager.connection.status == .connected,
            let session = manager.connection as? NETunnelProviderSession
        else { throw ControllerError.providerUnavailable }

        guard
            let group = Bundle.main.object(
                forInfoDictionaryKey: "KagiApplicationGroupIdentifier"
            ) as? String, !group.isEmpty,
            let container = FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: group
            )
        else { throw RemotePairingSharedCredentialStore.StoreError.sharedAccessGroupUnavailable }

        let directory = container.appendingPathComponent("Transfers", isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        )
        let directoryValues = try directory.resourceValues(forKeys: [
            .isDirectoryKey, .isSymbolicLinkKey,
        ])
        guard directoryValues.isDirectory == true, directoryValues.isSymbolicLink != true else {
            throw RemotePairingSharedCredentialStore.StoreError.sharedAccessGroupUnavailable
        }
        Self.removeExpiredTransferFiles(in: directory)
        let fileName = UUID().uuidString + ".ipa"
        let stagedURL = directory.appendingPathComponent(fileName)
        let scoped = sourceURL.startAccessingSecurityScopedResource()
        var mayRemoveStagedFile = true
        defer {
            if scoped { sourceURL.stopAccessingSecurityScopedResource() }
            if mayRemoveStagedFile {
                try? FileManager.default.removeItem(at: stagedURL)
            }
        }
        let sourceValues = try sourceURL.resourceValues(forKeys: [
            .isRegularFileKey, .isSymbolicLinkKey,
        ])
        let sourceAttributes = try FileManager.default.attributesOfItem(atPath: sourceURL.path)
        guard sourceValues.isRegularFile == true, sourceValues.isSymbolicLink != true,
            let sourceSize = sourceAttributes[.size] as? NSNumber,
            sourceSize.uint64Value > 0, sourceSize.uint64Value <= 2_000_000_000
        else {
            throw NSError(
                domain: "KagiStore.RemotePairingProvider",
                code: 3,
                userInfo: [NSLocalizedDescriptionKey: "The IPA is empty or exceeds the 2 GB transfer limit."]
            )
        }
        try FileManager.default.copyItem(at: sourceURL, to: stagedURL)
        let stagedValues = try stagedURL.resourceValues(forKeys: [
            .isRegularFileKey, .isSymbolicLinkKey,
        ])
        guard stagedValues.isRegularFile == true, stagedValues.isSymbolicLink != true else {
            throw NSError(
                domain: "KagiStore.RemotePairingProvider",
                code: 6,
                userInfo: [NSLocalizedDescriptionKey: "The staged IPA is not a regular file."]
            )
        }
        try FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: stagedURL.path
        )
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: 0o400)],
            ofItemAtPath: stagedURL.path)
        let digest = try Self.sha256(of: stagedURL)
        if let expectedSHA256,
            digest.caseInsensitiveCompare(expectedSHA256) != .orderedSame
        {
            throw NSError(
                domain: "KagiStore.RemotePairingProvider",
                code: 7,
                userInfo: [NSLocalizedDescriptionKey: "The staged IPA does not match the signed artifact digest."]
            )
        }
        let startResponse = try await Self.send(
            RemotePairingProviderRequest(
                operation: .installPackage,
                fileName: fileName,
                sha256: digest,
                bundleIdentifier: bundleIdentifier,
                operationID: operationID
            ),
            through: session
        )
        guard startResponse.succeeded, startResponse.state == "installing" else {
            throw NSError(
                domain: "KagiStore.RemotePairingProvider",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: startResponse.message ?? "The provider could not start InstallationProxy."]
            )
        }

        do {
            try await withTaskCancellationHandler {
                let deadline = Date().addingTimeInterval(900)
                while Date() < deadline {
                    try Task.checkCancellation()
                    let status = try await Self.send(
                        RemotePairingProviderRequest(
                            operation: .installStatus,
                            operationID: operationID
                        ),
                        through: session
                    )
                    if let fraction = status.progressFraction {
                        progress?(min(max(fraction, 0), 1), status.progressStage)
                    }
                    switch status.state {
                    case "installed":
                        progress?(1, "Complete")
                        return
                    case "failed":
                        throw NSError(
                            domain: "KagiStore.RemotePairingProvider",
                            code: 5,
                            userInfo: [
                                NSLocalizedDescriptionKey:
                                    status.message ?? "InstallationProxy failed."
                            ]
                        )
                    case "cancelled", "cancelling":
                        throw CancellationError()
                    case "installing":
                        try await Task.sleep(for: .milliseconds(500))
                    default:
                        throw ControllerError.providerUnavailable
                    }
                }
                throw ControllerError.connectionTimedOut
            } onCancel: {
                Task { @MainActor in
                    await RemotePairingPacketTunnelController()
                        .cancelInstallation(operationID: operationID, deviceUDID: deviceUDID)
                }
            }
        } catch {
            // Wait until the provider has stopped using the shared IPA before
            // the defer below removes the staged file.
            // Keep the App Group copy if neither a terminal provider
            // state nor provider shutdown can be confirmed. The bounded stale
            // transfer cleanup can remove it later; deleting it now could race
            // a still-running InstallationProxy reader.
            mayRemoveStagedFile = await cancelInstallation(
                operationID: operationID, deviceUDID: deviceUDID)
            throw error
        }
    }

    /// Cancels only the requested InstallationProxy operation. The authenticated
    /// device tunnel remains available when cancellation reaches a terminal
    /// state; provider shutdown is the bounded fallback if the operation cannot
    /// be observed stopping, because the shared IPA must not be removed while
    /// the extension may still be reading it.
    /// Returns true only when the provider reports a terminal operation state
    /// or iOS confirms that this provider has disconnected. Callers must retain
    /// the shared IPA if the result is false.
    func cancelInstallation(operationID: UUID, deviceUDID: String) async -> Bool {
        if let existing = Self.cancellationTasks[operationID] {
            return await existing.value
        }
        let task = Task { @MainActor [self] in
            await performCancellation(operationID: operationID, deviceUDID: deviceUDID)
        }
        Self.cancellationTasks[operationID] = task
        let safeToRemove = await task.value
        Self.cancellationTasks[operationID] = nil
        return safeToRemove
    }

    private func performCancellation(operationID: UUID, deviceUDID: String) async -> Bool {
        do {
            let manager = try await activeManager(for: deviceUDID)
            guard manager.connection.status == .connected,
                let session = manager.connection as? NETunnelProviderSession
            else {
                if manager.connection.status == .disconnected
                    || manager.connection.status == .invalid
                {
                    return true
                }
                return await stopAndConfirm(deviceUDID: deviceUDID)
            }

            let cancellation = try await Self.send(
                RemotePairingProviderRequest(
                    operation: .cancelInstall,
                    operationID: operationID
                ),
                through: session)
            guard cancellation.succeeded, cancellation.state != "unknown" else {
                return await stopAndConfirm(deviceUDID: deviceUDID)
            }

            let deadline = Date().addingTimeInterval(30)
            while Date() < deadline {
                let status = try await Self.send(
                    RemotePairingProviderRequest(
                        operation: .installStatus,
                        operationID: operationID
                    ),
                    through: session)
                if status.installHasReachedTerminalState { return true }
                guard status.state == "installing" || status.state == "cancelling" else {
                    return await stopAndConfirm(deviceUDID: deviceUDID)
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
        } catch {
            // Provider IPC cannot prove the operation stopped; only a confirmed
            // iOS disconnect permits the caller to remove the shared IPA.
        }
        return await stopAndConfirm(deviceUDID: deviceUDID)
    }

    private func stopAndConfirm(deviceUDID: String) async -> Bool {
        do {
            try await stop(deviceUDID: deviceUDID)
            return true
        } catch {
            return false
        }
    }

    /// Reconciles the last durable provider operation without ever
    /// promoting an interrupted/unknown state to a successful install.
    func recoverInstallation(deviceUDID: String) async -> RemotePairingInstallRecoveryJournal.Entry? {
        guard let journal = RemotePairingInstallRecoveryJournal(),
            let loaded = try? journal.load(deviceUDID: deviceUDID),
            loaded.deviceUDID.caseInsensitiveCompare(deviceUDID) == .orderedSame
        else { return nil }
        var entry = loaded

        if entry.state == "installing" || entry.state == "cancelling" {
            var providerMayBeRecovering = false
            do {
                let manager = try await activeManager(for: deviceUDID)
                let connectionStatus = manager.connection.status
                providerMayBeRecovering = [
                    .connecting, .connected, .reasserting, .disconnecting,
                ].contains(connectionStatus)
                guard connectionStatus == .connected,
                    let session = manager.connection as? NETunnelProviderSession
                else { throw ControllerError.providerUnavailable }
                let response = try await Self.send(
                    RemotePairingProviderRequest(
                        operation: .installStatus,
                        operationID: entry.operationID
                    ),
                    through: session
                )
                guard response.state != "unknown" else {
                    entry.state = "interrupted"
                    entry.message = "The active provider no longer retains this operation. Verify the app on the device before retrying."
                    try journal.save(entry)
                    return entry
                }
                entry.state = response.state
                entry.progressFraction = response.progressFraction ?? entry.progressFraction
                entry.progressStage = response.progressStage ?? entry.progressStage
                entry.message = response.message
                // Persist the provider's authoritative status before exposing
                // it as recovered UI state. Otherwise a later provider relaunch
                // could reinterpret a confirmed terminal result as interrupted.
                try journal.save(entry)
            } catch {
                if providerMayBeRecovering {
                    // A connecting/reasserting/disconnecting provider may still
                    // own the operation. Do not convert it to interrupted yet.
                    entry.message = "The provider is reconnecting or has not answered the recovery status request yet."
                } else {
                    entry.state = "interrupted"
                    entry.message = "The provider operation could not be recovered. Verify the app on the device before retrying."
                    try? journal.save(entry)
                }
            }
        }
        return entry
    }

    /// Resolves an interrupted operation only after the user has
    /// independently verified that no installation is still running.
    /// The result remains unknown; this is not an install-success assertion.
    func resolveInterruptedInstall(
        operationID: UUID,
        deviceUDID: String
    ) async throws {
        let manager = try await activeManager(for: deviceUDID)
        guard manager.connection.status == .connected,
            let session = manager.connection as? NETunnelProviderSession
        else { throw ControllerError.providerUnavailable }

        let response = try await Self.send(
            RemotePairingProviderRequest(
                operation: .resolveInterruptedInstall,
                operationID: operationID
            ),
            through: session)
        guard response.succeeded, response.state == "abandoned" else {
            throw NSError(
                domain: "KagiStore.RemotePairingProvider",
                code: 22,
                userInfo: [
                    NSLocalizedDescriptionKey:
                        response.message ?? "The interrupted operation could not be reconciled."
                ])
        }

        // The user has confirmed that the provider is no longer consuming
        // this transfer. Remove only the UUID-named IPA recorded for this
        // exact device operation; never sweep the transfer directory here.
        if let journal = RemotePairingInstallRecoveryJournal(),
            let entry = try? journal.load(deviceUDID: deviceUDID),
            entry.operationID == operationID,
            UUID(uuidString: String(entry.stagedFileName.dropLast(4))) != nil,
            let group = Bundle.main.object(
                forInfoDictionaryKey: "KagiApplicationGroupIdentifier") as? String,
            let container = FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: group)
        {
            let transferURL =
                container
                .appendingPathComponent("Transfers", isDirectory: true)
                .appendingPathComponent(entry.stagedFileName)
            if FileManager.default.fileExists(atPath: transferURL.path) {
                try FileManager.default.removeItem(at: transferURL)
            }
        }
    }

    func uninstallApplication(
        bundleIdentifier: String,
        deviceUDID: String
    ) async throws {
        let manager = try await activeManager(for: deviceUDID)
        guard manager.connection.status == .connected,
            let session = manager.connection as? NETunnelProviderSession
        else { throw ControllerError.providerUnavailable }
        let request = RemotePairingProviderRequest(
            operation: .uninstallApplication,
            bundleIdentifier: bundleIdentifier
        )
        let response = try await Self.send(request, through: session)
        guard response.succeeded else {
            throw NSError(
                domain: "KagiStore.RemotePairingProvider",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: response.message ?? "The device rejected the removal request."]
            )
        }
    }

    func activeDeviceUDID() async throws -> String {
        let manager = try await activeManager()
        guard
            let configuration = (manager.protocolConfiguration as? NETunnelProviderProtocol)?
                .providerConfiguration,
            let identifier = configuration["deviceUDID"] as? String,
            !identifier.isEmpty, identifier.utf8.count <= 160
        else { throw ControllerError.providerUnavailable }
        return identifier
    }

    func providerStatus(deviceUDID: String? = nil) async throws -> String {
        let manager: NETunnelProviderManager
        if let deviceUDID {
            manager = try await activeManager(for: deviceUDID)
        } else {
            manager = try await activeManager()
        }
        guard let session = manager.connection as? NETunnelProviderSession else {
            throw ControllerError.providerUnavailable
        }
        let response = try await Self.send(
            RemotePairingProviderRequest(operation: .status),
            through: session
        )
        return response.state
    }

    func providerCapabilities() async throws -> DeviceLinkCapabilities {
        let manager = try await activeManager()
        guard manager.connection.status == .connected,
            let session = manager.connection as? NETunnelProviderSession
        else { throw ControllerError.providerUnavailable }
        let response = try await Self.send(
            RemotePairingProviderRequest(operation: .status),
            through: session
        )
        guard response.succeeded, response.state == "connected" else {
            throw ControllerError.providerUnavailable
        }
        return DeviceLinkCapabilities(
            rawValue: (response.capabilitiesRawValue ?? 0) & DeviceLinkCapabilities.allKnown.rawValue)
    }

    func installedApps(deviceUDID: String) async -> DeviceAppListing {
        do {
            let manager = try await activeManager(for: deviceUDID)
            guard manager.connection.status == .connected,
                let session = manager.connection as? NETunnelProviderSession
            else {
                return .unavailable(.unauthenticated, deviceUDID: deviceUDID, at: Date())
            }

            var allApps: [DeviceAppRecord] = []
            var expectedTotal: Int?
            var offset = 0
            let pageLimit = 50
            while true {
                let request = RemotePairingProviderRequest(
                    operation: .listInstalledApps,
                    pageOffset: offset,
                    pageLimit: pageLimit
                )
                let response = try await Self.send(request, through: session)
                guard response.succeeded, response.state == "listed",
                    let rows = response.apps,
                    let total = response.totalCount, total >= 0, total <= 10_000,
                    let complete = response.isComplete
                else {
                    return .unavailable(.deviceRejected, deviceUDID: deviceUDID, at: Date())
                }
                if let expectedTotal, expectedTotal != total {
                    return .unavailable(.deviceRejected, deviceUDID: deviceUDID, at: Date())
                }
                expectedTotal = total
                guard rows.count <= pageLimit,
                    rows.count <= total - min(offset, total)
                else {
                    return .unavailable(.deviceRejected, deviceUDID: deviceUDID, at: Date())
                }
                allApps.append(contentsOf: rows)
                guard allApps.count <= total else {
                    return .unavailable(.deviceRejected, deviceUDID: deviceUDID, at: Date())
                }
                if complete {
                    guard response.nextOffset == nil, allApps.count == total else {
                        return .unavailable(.deviceRejected, deviceUDID: deviceUDID, at: Date())
                    }
                    break
                }
                guard let next = response.nextOffset,
                    next == offset + rows.count, next > offset,
                    allApps.count < total
                else {
                    return .unavailable(.deviceRejected, deviceUDID: deviceUDID, at: Date())
                }
                offset = next
            }

            let page = DeviceListingPage(
                provenance: DeviceListingProvenance(
                    deviceUDID: deviceUDID,
                    completeness: .complete
                ),
                apps: allApps
            )
            return .listed(page)
        } catch {
            return .unavailable(.deviceRejected, deviceUDID: deviceUDID, at: Date())
        }
    }

    func archiveAppData(
        bundleIdentifier: String,
        access: AppDataAccess,
        deviceUDID: String
    ) async throws -> URL {
        guard BundleIdentifierPolicy.isValid(bundleIdentifier) else {
            throw RemoteServiceDiscoveryHouseArrestClient.ClientError.invalidBundleIdentifier
        }
        let manager = try await activeManager(for: deviceUDID)
        guard manager.connection.status == .connected,
            let session = manager.connection as? NETunnelProviderSession
        else { throw ControllerError.providerUnavailable }
        guard
            let group = Bundle.main.object(
                forInfoDictionaryKey: "KagiApplicationGroupIdentifier") as? String,
            !group.isEmpty,
            let container = FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: group)
        else {
            throw RemotePairingSharedCredentialStore.StoreError.sharedAccessGroupUnavailable
        }
        let directory = container.appendingPathComponent("Transfers", isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        let values = try directory.resourceValues(
            forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else {
            throw RemotePairingSharedCredentialStore.StoreError.sharedAccessGroupUnavailable
        }
        let fileName = UUID().uuidString + ".zip"
        let archiveURL = directory.appendingPathComponent(fileName)
        let response = try await Self.send(
            RemotePairingProviderRequest(
                operation: .archiveAppData,
                fileName: fileName,
                bundleIdentifier: bundleIdentifier,
                appDataAccess: access.rawValue),
            through: session)
        guard response.succeeded, response.state == "app-data-archived" else {
            try? FileManager.default.removeItem(at: archiveURL)
            throw NSError(
                domain: "KagiStore.RemotePairingProvider", code: 41,
                userInfo: [
                    NSLocalizedDescriptionKey:
                        response.message ?? "The device could not archive the selected app container."
                ])
        }
        let archiveValues = try archiveURL.resourceValues(
            forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard archiveValues.isRegularFile == true,
            archiveValues.isSymbolicLink != true,
            let archiveSize = archiveValues.fileSize,
            archiveSize > 0,
            archiveSize <= Int(RemoteServiceDiscoveryHouseArrestClient.maximumTotalBytes)
        else {
            try? FileManager.default.removeItem(at: archiveURL)
            throw RemoteServiceDiscoveryHouseArrestClient.ClientError.invalidArchive
        }
        return archiveURL
    }

    func restoreAppData(
        from sourceURL: URL,
        bundleIdentifier: String,
        deviceUDID: String
    ) async throws {
        let values = try sourceURL.resourceValues(
            forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
            let size = values.fileSize, size > 0,
            size <= Int(RemoteServiceDiscoveryHouseArrestClient.maximumTotalBytes)
        else { throw RemoteServiceDiscoveryHouseArrestClient.ClientError.invalidArchive }

        let manager = try await activeManager(for: deviceUDID)
        guard manager.connection.status == .connected,
            let session = manager.connection as? NETunnelProviderSession
        else { throw ControllerError.providerUnavailable }
        guard
            let group = Bundle.main.object(
                forInfoDictionaryKey: "KagiApplicationGroupIdentifier") as? String,
            !group.isEmpty,
            let container = FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: group)
        else {
            throw RemotePairingSharedCredentialStore.StoreError.sharedAccessGroupUnavailable
        }
        let directory = container.appendingPathComponent("Transfers", isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        let directoryValues = try directory.resourceValues(
            forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard directoryValues.isDirectory == true, directoryValues.isSymbolicLink != true else {
            throw RemotePairingSharedCredentialStore.StoreError.sharedAccessGroupUnavailable
        }
        let fileName = UUID().uuidString + ".zip"
        let stagedURL = directory.appendingPathComponent(fileName)
        defer { try? FileManager.default.removeItem(at: stagedURL) }
        try FileManager.default.copyItem(at: sourceURL, to: stagedURL)
        let digest = try Self.sha256(of: stagedURL)
        let response = try await Self.send(
            RemotePairingProviderRequest(
                operation: .restoreAppData,
                fileName: fileName,
                sha256: digest,
                bundleIdentifier: bundleIdentifier),
            through: session)
        guard response.succeeded, response.state == "app-data-restored" else {
            throw NSError(
                domain: "KagiStore.RemotePairingProvider", code: 42,
                userInfo: [
                    NSLocalizedDescriptionKey:
                        response.message ?? "The device could not restore the selected app data."
                ])
        }
    }

    func provisioningProfiles(
        deviceUDID: String
    ) async throws -> [RemotePairingProvisioningProfileSummary] {
        let manager = try await activeManager(for: deviceUDID)
        guard manager.connection.status == .connected,
            let session = manager.connection as? NETunnelProviderSession
        else { throw ControllerError.providerUnavailable }
        let response = try await Self.send(
            RemotePairingProviderRequest(operation: .listProvisioningProfiles),
            through: session)
        guard response.succeeded, response.state == "profiles-listed",
            let profiles = response.provisioningProfiles,
            profiles.count <= RemotePairingProvisioningProfileSummary.maximumIPCCount
        else {
            throw NSError(
                domain: "KagiStore.RemotePairingProvider", code: 31,
                userInfo: [
                    NSLocalizedDescriptionKey:
                        response.message ?? "The device did not return a valid provisioning-profile list."
                ])
        }
        return profiles
    }

    func installProvisioningProfile(
        at sourceURL: URL,
        deviceUDID: String
    ) async throws {
        let scoped = sourceURL.startAccessingSecurityScopedResource()
        defer { if scoped { sourceURL.stopAccessingSecurityScopedResource() } }
        let profile = try ProvisioningProfile.parse(contentsOf: sourceURL)
        guard profile.signatureVerified, profile.isValid() else {
            throw ProvisioningProfile.ProfileError.invalidSignature
        }
        let manager = try await activeManager(for: deviceUDID)
        guard manager.connection.status == .connected,
            let session = manager.connection as? NETunnelProviderSession
        else { throw ControllerError.providerUnavailable }
        guard
            let group = Bundle.main.object(
                forInfoDictionaryKey: "KagiApplicationGroupIdentifier") as? String,
            !group.isEmpty,
            let container = FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: group)
        else {
            throw RemotePairingSharedCredentialStore.StoreError.sharedAccessGroupUnavailable
        }
        let directory = container.appendingPathComponent("Transfers", isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        let directoryValues = try directory.resourceValues(forKeys: [
            .isDirectoryKey, .isSymbolicLinkKey,
        ])
        guard directoryValues.isDirectory == true, directoryValues.isSymbolicLink != true else {
            throw RemotePairingSharedCredentialStore.StoreError.sharedAccessGroupUnavailable
        }
        let stagedURL = directory.appendingPathComponent(UUID().uuidString + ".mobileprovision")
        defer { try? FileManager.default.removeItem(at: stagedURL) }
        try FileManager.default.copyItem(at: sourceURL, to: stagedURL)
        try FileManager.default.setAttributes(
            [
                .protectionKey: FileProtectionType.completeUntilFirstUserAuthentication,
                .posixPermissions: NSNumber(value: 0o400),
            ],
            ofItemAtPath: stagedURL.path)
        let digest = try Self.sha256(of: stagedURL)
        guard digest == Self.sha256Hex(profile.rawData) else {
            throw NSError(
                domain: "KagiStore.RemotePairingProvider", code: 32,
                userInfo: [
                    NSLocalizedDescriptionKey:
                        "The staged provisioning profile changed before transfer."
                ])
        }
        let response = try await Self.send(
            RemotePairingProviderRequest(
                operation: .installProvisioningProfile,
                fileName: stagedURL.lastPathComponent,
                sha256: digest),
            through: session)
        guard response.succeeded, response.state == "profile-installed",
            response.message?.caseInsensitiveCompare(profile.uuid) == .orderedSame
        else {
            throw NSError(
                domain: "KagiStore.RemotePairingProvider", code: 33,
                userInfo: [
                    NSLocalizedDescriptionKey:
                        response.message ?? "The device rejected the provisioning profile."
                ])
        }
    }

    func installProvisioningProfile(
        data: Data,
        deviceUDID: String
    ) async throws {
        guard !data.isEmpty, data.count <= ProvisioningProfile.maximumImportSize else {
            throw ProvisioningProfile.ProfileError.tooLarge
        }
        let profile = try ProvisioningProfile.parse(data)
        guard profile.signatureVerified, profile.isValid() else {
            throw ProvisioningProfile.ProfileError.invalidSignature
        }
        guard
            let group = Bundle.main.object(
                forInfoDictionaryKey: "KagiApplicationGroupIdentifier") as? String,
            !group.isEmpty,
            let container = FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: group)
        else {
            throw RemotePairingSharedCredentialStore.StoreError.sharedAccessGroupUnavailable
        }
        let directory = container.appendingPathComponent("Transfers", isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else {
            throw RemotePairingSharedCredentialStore.StoreError.sharedAccessGroupUnavailable
        }
        let staged = directory.appendingPathComponent(UUID().uuidString + ".mobileprovision")
        defer { try? FileManager.default.removeItem(at: staged) }
        try data.write(to: staged, options: .atomic)
        try await installProvisioningProfile(at: staged, deviceUDID: deviceUDID)
    }

    func removeProvisioningProfile(
        identifier: String,
        deviceUDID: String
    ) async throws {
        guard UUID(uuidString: identifier) != nil else {
            throw NSError(
                domain: "KagiStore.RemotePairingProvider", code: 34,
                userInfo: [NSLocalizedDescriptionKey: "The provisioning profile identifier is invalid."])
        }
        let manager = try await activeManager(for: deviceUDID)
        guard manager.connection.status == .connected,
            let session = manager.connection as? NETunnelProviderSession
        else { throw ControllerError.providerUnavailable }
        let response = try await Self.send(
            RemotePairingProviderRequest(
                operation: .removeProvisioningProfile,
                profileIdentifier: identifier),
            through: session)
        guard response.succeeded, response.state == "profile-removed",
            response.message?.caseInsensitiveCompare(identifier) == .orderedSame
        else {
            throw NSError(
                domain: "KagiStore.RemotePairingProvider", code: 35,
                userInfo: [
                    NSLocalizedDescriptionKey:
                        response.message ?? "The device rejected provisioning-profile removal."
                ])
        }
    }

    private func activeManager(for deviceUDID: String) async throws -> NETunnelProviderManager {
        let manager = try await activeManager()
        guard
            let configuredUDID = (manager.protocolConfiguration as? NETunnelProviderProtocol)?
                .providerConfiguration?["deviceUDID"] as? String,
            configuredUDID.caseInsensitiveCompare(deviceUDID) == .orderedSame
        else { throw ControllerError.deviceMismatch }
        return manager
    }

    private func activeManager() async throws -> NETunnelProviderManager {
        guard let hostBundleID = Bundle.main.bundleIdentifier else {
            throw ControllerError.missingHostBundleIdentifier
        }
        let providerID = hostBundleID + providerSuffix
        let managers = try await Self.loadManagers()
        guard
            let manager = managers.first(where: {
                ($0.protocolConfiguration as? NETunnelProviderProtocol)?
                    .providerBundleIdentifier == providerID
            })
        else { throw ControllerError.providerUnavailable }
        return manager
    }

    private static func send(
        _ request: RemotePairingProviderRequest,
        through session: NETunnelProviderSession
    ) async throws -> RemotePairingProviderResponse {
        let payload = try JSONEncoder().encode(request)
        return try await withCheckedThrowingContinuation { continuation in
            let gate = ProviderMessageContinuation(continuation)
            DispatchQueue.global(qos: .userInitiated).asyncAfter(
                deadline: .now() + 20
            ) {
                gate.finish(
                    .failure(
                        NSError(
                            domain: "KagiStore.RemotePairingProvider",
                            code: 20,
                            userInfo: [
                                NSLocalizedDescriptionKey:
                                    "The Packet Tunnel Provider did not answer the control request before the timeout."
                            ])))
            }
            do {
                try session.sendProviderMessage(payload) { data in
                    guard let data,
                        let response = try? JSONDecoder().decode(
                            RemotePairingProviderResponse.self, from: data
                        ),
                        response.version == 1,
                        response.requestID == request.requestID
                    else {
                        gate.finish(
                            .failure(
                                NSError(
                                    domain: "KagiStore.RemotePairingProvider",
                                    code: 21,
                                    userInfo: [
                                        NSLocalizedDescriptionKey: "The provider returned an invalid or mismatched control response."
                                    ])))
                        return
                    }
                    gate.finish(.success(response))
                }
            } catch {
                gate.finish(.failure(error))
            }
        }
    }

    /// Removes only UUID-named IPA files older than one day. This recovers
    /// host-crash leftovers without touching recent or non-package App Group data.
    private static func removeExpiredTransferFiles(
        in directory: URL,
        now: Date = Date()
    ) {
        // If the shared recovery journal cannot be read, do not perform
        // destructive age-based cleanup. An old file may still be referenced
        // by a provider operation whose terminal state was never confirmed.
        guard let journal = RemotePairingInstallRecoveryJournal(),
            let protectedNames = try? journal.protectedStagedFileNames()
        else { return }

        let cutoff = now.addingTimeInterval(-86_400)
        guard
            let files = try? FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles])
        else { return }
        for file in files where file.pathExtension.lowercased() == "ipa" {
            guard !protectedNames.contains(file.lastPathComponent),
                UUID(uuidString: file.deletingPathExtension().lastPathComponent) != nil,
                let values = try? file.resourceValues(forKeys: [
                    .contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey,
                ]),
                values.isRegularFile == true, values.isSymbolicLink != true,
                let modified = values.contentModificationDate, modified < cutoff
            else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = CryptoKit.SHA256()
        while let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    func stop(deviceUDID: String? = nil) async throws {
        guard let hostBundleID = Bundle.main.bundleIdentifier else {
            throw ControllerError.missingHostBundleIdentifier
        }
        let providerID = hostBundleID + providerSuffix
        let managers = try await Self.loadManagers()
        guard
            let manager = managers.first(where: {
                ($0.protocolConfiguration as? NETunnelProviderProtocol)?
                    .providerBundleIdentifier == providerID
            })
        else { return }
        if manager.connection.status == .disconnected || manager.connection.status == .invalid {
            return
        }
        if let deviceUDID {
            let configuredUDID =
                (manager.protocolConfiguration as? NETunnelProviderProtocol)?
                .providerConfiguration?["deviceUDID"] as? String
            guard configuredUDID?.caseInsensitiveCompare(deviceUDID) == .orderedSame else {
                throw ControllerError.deviceMismatch
            }
        }
        manager.connection.stopVPNTunnel()
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            switch manager.connection.status {
            case .disconnected, .invalid:
                return
            case .connecting, .connected, .reasserting, .disconnecting:
                try await Task.sleep(for: .milliseconds(250))
            @unknown default:
                try await Task.sleep(for: .milliseconds(250))
            }
        }
        throw ControllerError.connectionTimedOut
    }

    /// Retries only a transient provider-start timeout. Authentication,
    /// entitlement, configuration and identity failures are surfaced immediately.
    /// Each retry confirms provider shutdown before reusing shared credentials.
    private func startProviderWithRetry(
        _ manager: NETunnelProviderManager,
        deviceUDID: String
    ) async throws {
        for attempt in 0..<3 {
            do {
                try manager.connection.startVPNTunnel()
                try await Self.waitUntilConnected(manager, timeout: 20)
                return
            } catch {
                guard attempt < 2,
                    case ControllerError.connectionTimedOut = error
                else { throw error }
                try await stop(deviceUDID: deviceUDID)
                try await Task.sleep(for: .seconds(Int64(attempt + 1)))
                try await Self.reload(manager)
            }
        }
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
            case .disconnected:
                // A provider-side Pair-Verify failure is surfaced by
                // NetworkExtension after the extension exits. Preserve that
                // code instead of turning an explicit rejection into a timeout.
                if let failure = try? await manager.connection.fetchLastDisconnectError() {
                    throw failure
                }
                try await Task.sleep(for: .milliseconds(500))
            case .connecting, .reasserting, .disconnecting:
                try await Task.sleep(for: .milliseconds(500))
            @unknown default:
                try await Task.sleep(for: .milliseconds(500))
            }
        }
        throw ControllerError.connectionTimedOut
    }

    private static func loadManagers() async throws -> [NETunnelProviderManager] {
        let snapshot = try await withCheckedThrowingContinuation {
            (continuation: CheckedContinuation<TunnelProviderManagerSnapshot, Error>) in
            NETunnelProviderManager.loadAllFromPreferences { managers, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: TunnelProviderManagerSnapshot(managers ?? []))
                }
            }
        }
        return snapshot.managers
    }

    private static func save(_ manager: NETunnelProviderManager) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            manager.saveToPreferences { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume(returning: ()) }
            }
        }
    }

    private static func reload(_ manager: NETunnelProviderManager) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            manager.loadFromPreferences { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume(returning: ()) }
            }
        }
    }

}
