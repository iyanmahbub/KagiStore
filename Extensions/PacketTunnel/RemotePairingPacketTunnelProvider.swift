//
//  RemotePairingPacketTunnelProvider.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import CryptoKit
import Foundation
import Network
import NetworkExtension
import KagiStoreKit

/// Owns NEPacketTunnelFlow and performs the authenticated RemotePairing →
/// CDTunnel → QUIC → RSD bootstrap inside the extension process.
final class RemotePairingPacketTunnelProvider: NEPacketTunnelProvider, @unchecked Sendable {
    private final class StartCompletionBox: @unchecked Sendable {
        let handler: (Error?) -> Void
        init(_ handler: @escaping (Error?) -> Void) { self.handler = handler }
    }

    private final class StopCompletionBox: @unchecked Sendable {
        let handler: () -> Void
        init(_ handler: @escaping () -> Void) { self.handler = handler }
    }

    private final class MessageCompletionBox: @unchecked Sendable {
        let handler: (Data?) -> Void
        init(_ handler: @escaping (Data?) -> Void) { self.handler = handler }
    }
    private enum ConfigurationKey {
        static let deviceUDID = "deviceUDID"
        static let serviceName = "serviceName"
        static let serviceType = "serviceType"
        static let serviceDomain = "serviceDomain"
        static let peerIdentifier = "peerIdentifier"
    }

    private enum ProviderError: LocalizedError {
        case missingConfiguration
        case invalidConfiguration
        case unavailableCredentials
        case invalidPeerIdentifier
        case duplicateStart
        case recoveryJournalUnavailable
        case staleStagingCleanupFailed

        var errorDescription: String? {
            switch self {
            case .missingConfiguration:
                return "The app did not provide a selected device connection configuration."
            case .invalidConfiguration:
                return "The device connection configuration is invalid."
            case .unavailableCredentials:
                return "The selected pairing record or confirmed peer trust pin is unavailable to the extension."
            case .invalidPeerIdentifier:
                return "The confirmed RemotePairing peer identifier is not a valid RSD UUID; the tunnel was not started."
            case .duplicateStart:
                return "A device tunnel session is already starting or active."
            case .recoveryJournalUnavailable:
                return "The device installation recovery journal is unavailable."
            case .staleStagingCleanupFailed:
                return "A previous remote staging file could not be safely removed."
            }
        }
    }

    private let stateLock = NSLock()
    private var activeSession: RemoteServiceDiscoveryDeviceSession?
    private var startInProgress = false
    private var startTask: Task<Void, Never>?
    private let installOperation = ProviderInstallOperation()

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
        let completion = StartCompletionBox(completionHandler)
        let task = Task { [weak self, completion] in
            guard let self else {
                completion.handler(CancellationError())
                return
            }
            do {
                let session = try await openAuthenticatedSession()
                await installOperation.restore(for: session)
                // Reconcile any terminal operation's exact remote staging
                // file as soon as its authenticated device session returns.
                // Interrupted operations remain protected until explicit user
                // confirmation; cleanup failure never blocks tunnel readiness.
                _ = await installOperation.cleanupInterruptedStaging(using: session)
                guard !Task.isCancelled else {
                    await session.closeAndRevokeRoute()
                    throw CancellationError()
                }
                let stillStarting = stateLock.withLock { () -> Bool in
                    guard startInProgress else { return false }
                    activeSession = session
                    startInProgress = false
                    startTask = nil
                    return true
                }
                guard stillStarting else {
                    await session.closeAndRevokeRoute()
                    completion.handler(CancellationError())
                    return
                }
                completion.handler(nil)
            } catch {
                // CDTunnel settings are installed before QUIC/RSD completes.
                // If any later authentication or route step fails, remove the
                // partially configured virtual interface before reporting failure.
                await clearTunnelNetworkSettings()
                stateLock.withLock {
                    startInProgress = false
                    startTask = nil
                }
                // Preserve the typed Pair-Verify rejection/identity result
                // across the Network Extension process boundary.
                completion.handler(RemotePairingTransportFailure.bridge(error))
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
        let completion = StopCompletionBox(completionHandler)
        Task { [completion, installOperation, pendingStart] in
            await installOperation.cancelCurrentAndWait()
            await pendingStart?.value
            await session?.closeAndRevokeRoute()
            await clearTunnelNetworkSettings()
            completion.handler()
        }
    }

    override func handleAppMessage(
        _ messageData: Data,
        completionHandler: ((Data?) -> Void)? = nil
    ) {
        guard messageData.count <= 16_384,
            let request = try? JSONDecoder().decode(
                RemotePairingProviderRequest.self, from: messageData
            ),
            request.version == 1
        else {
            completionHandler?(nil)
            return
        }
        let completion = MessageCompletionBox(completionHandler ?? { _ in })
        Task { [weak self, completion] in
            guard let self else {
                completion.handler(nil)
                return
            }
            let response = await process(request)
            guard let encoded = try? JSONEncoder().encode(response),
                encoded.count <= 1_048_576
            else {
                completion.handler(nil)
                return
            }
            completion.handler(encoded)
        }
    }

    private func process(
        _ request: RemotePairingProviderRequest
    ) async -> RemotePairingProviderResponse {
        let (session, starting) = stateLock.withLock {
            (activeSession, startInProgress)
        }

        guard let session else {
            return RemotePairingProviderResponse(
                requestID: request.requestID,
                succeeded: false,
                state: starting ? "connecting" : "disconnected",
                message: "No authenticated device session is active."
            )
        }

        do {
            switch request.operation {
            case .status:
                try await session.validateRoute()
                var capabilities = await session.negotiatedCapabilities()
                if !(await installOperation.canInstall()) {
                    capabilities.subtract([.installPackage, .cancelInstall])
                }
                return RemotePairingProviderResponse(
                    requestID: request.requestID,
                    succeeded: true,
                    state: "connected",
                    capabilitiesRawValue: capabilities.rawValue
                )
            case .listInstalledApps:
                guard let offset = request.pageOffset,
                    let limit = request.pageLimit,
                    offset >= 0, limit > 0, limit <= 50
                else { throw ProviderError.invalidConfiguration }
                switch try await session.installedApps() {
                case .listed(let page):
                    guard offset <= page.apps.count else {
                        throw ProviderError.invalidConfiguration
                    }
                    let end = min(offset + limit, page.apps.count)
                    let rows = Array(page.apps[offset..<end])
                    let complete = end == page.apps.count
                    return RemotePairingProviderResponse(
                        requestID: request.requestID,
                        succeeded: true,
                        state: "listed",
                        apps: rows,
                        totalCount: page.apps.count,
                        nextOffset: complete ? nil : end,
                        isComplete: complete
                    )
                case .unavailable(let reason, _, _):
                    return RemotePairingProviderResponse(
                        requestID: request.requestID,
                        succeeded: false,
                        state: "unavailable",
                        message: reason.explanation
                    )
                }
            case .installPackage:
                guard let operationID = request.operationID,
                    let fileName = request.fileName,
                    let expectedDigest = request.sha256,
                    let fileURL = try transferFileURL(named: fileName, expectedExtension: "ipa"),
                    try Self.matchesSHA256(fileURL, expected: expectedDigest)
                else {
                    throw ProviderError.invalidConfiguration
                }
                guard await installOperation.canInstall() else {
                    throw ProviderError.recoveryJournalUnavailable
                }
                guard !(await installOperation.isBusy()) else {
                    throw ProviderError.duplicateStart
                }
                guard await installOperation.cleanupInterruptedStaging(using: session) else {
                    throw ProviderError.staleStagingCleanupFailed
                }
                guard
                    try await installOperation.start(
                        id: operationID, session: session, packageURL: fileURL,
                        bundleIdentifier: request.bundleIdentifier)
                else { throw ProviderError.duplicateStart }
                return RemotePairingProviderResponse(
                    requestID: request.requestID,
                    succeeded: true,
                    state: "installing",
                    progressFraction: 0
                )
            case .installStatus:
                guard let operationID = request.operationID else {
                    throw ProviderError.invalidConfiguration
                }
                let snapshot = await installOperation.snapshot(for: operationID)
                return RemotePairingProviderResponse(
                    requestID: request.requestID,
                    // succeeded describes whether the requested operation ID
                    // was found, not whether the installation itself succeeded.
                    // Failed, cancelled and interrupted are valid terminal/status
                    // results; only an unknown ID is an IPC lookup failure.
                    succeeded: snapshot.state != "unknown",
                    state: snapshot.state,
                    message: snapshot.message,
                    progressFraction: snapshot.progressFraction,
                    progressStage: snapshot.progressStage
                )
            case .cancelInstall:
                guard let operationID = request.operationID else {
                    throw ProviderError.invalidConfiguration
                }
                await installOperation.cancel(id: operationID)
                let snapshot = await installOperation.snapshot(for: operationID)
                return RemotePairingProviderResponse(
                    requestID: request.requestID,
                    // A cancellation request for an unknown operation must
                    // not be acknowledged as accepted. Existing operations may
                    // already be terminal, in which case their state is returned.
                    succeeded: snapshot.state != "unknown",
                    state: snapshot.state,
                    message: snapshot.message,
                    progressFraction: snapshot.progressFraction,
                    progressStage: snapshot.progressStage
                )
            case .resolveInterruptedInstall:
                guard let operationID = request.operationID else {
                    throw ProviderError.invalidConfiguration
                }
                let snapshot = try await installOperation.resolveInterrupted(
                    id: operationID,
                    session: session)
                return RemotePairingProviderResponse(
                    requestID: request.requestID,
                    succeeded: snapshot.state == "abandoned",
                    state: snapshot.state,
                    message: snapshot.message,
                    progressFraction: snapshot.progressFraction,
                    progressStage: snapshot.progressStage
                )
            case .listProvisioningProfiles:
                let payloads = try await session.provisioningProfiles()
                guard payloads.count <= RemotePairingProvisioningProfileSummary.maximumIPCCount else {
                    throw ProviderError.invalidConfiguration
                }
                let profiles = try payloads.map { payload -> RemotePairingProvisioningProfileSummary in
                    let profile = try ProvisioningProfile.parse(payload)
                    return RemotePairingProvisioningProfileSummary(
                        uuid: profile.uuid,
                        name: profile.name,
                        teamName: profile.teamName,
                        expirationDate: profile.expirationDate,
                        signatureVerified: profile.signatureVerified
                    )
                }.sorted { $0.expirationDate < $1.expirationDate }
                return RemotePairingProviderResponse(
                    requestID: request.requestID,
                    succeeded: true,
                    state: "profiles-listed",
                    provisioningProfiles: profiles
                )
            case .installProvisioningProfile:
                guard let fileName = request.fileName,
                    let expectedDigest = request.sha256,
                    let fileURL = try transferFileURL(
                        named: fileName, expectedExtension: "mobileprovision"),
                    try Self.matchesSHA256(fileURL, expected: expectedDigest)
                else { throw ProviderError.invalidConfiguration }
                let profile = try ProvisioningProfile.parse(contentsOf: fileURL)
                guard profile.signatureVerified, profile.isValid() else {
                    throw ProviderError.invalidConfiguration
                }
                try await session.installProvisioningProfile(profile.rawData)
                return RemotePairingProviderResponse(
                    requestID: request.requestID,
                    succeeded: true,
                    state: "profile-installed",
                    message: profile.uuid
                )
            case .removeProvisioningProfile:
                guard let identifier = request.profileIdentifier,
                    UUID(uuidString: identifier) != nil
                else { throw ProviderError.invalidConfiguration }
                try await session.removeProvisioningProfile(identifier: identifier)
                return RemotePairingProviderResponse(
                    requestID: request.requestID,
                    succeeded: true,
                    state: "profile-removed",
                    message: identifier
                )
            case .archiveAppData:
                guard let identifier = request.bundleIdentifier,
                    Self.isValidBundleIdentifier(identifier),
                    let rawAccess = request.appDataAccess,
                    let access = AppDataAccess(rawValue: rawAccess),
                    let fileName = request.fileName,
                    let fileURL = try transferOutputFileURL(
                        named: fileName, expectedExtension: "zip")
                else { throw ProviderError.invalidConfiguration }
                _ = try await session.archiveAppData(
                    bundleIdentifier: identifier, access: access, to: fileURL)
                return RemotePairingProviderResponse(
                    requestID: request.requestID,
                    succeeded: true,
                    state: "app-data-archived",
                    message: fileName)
            case .restoreAppData:
                guard let identifier = request.bundleIdentifier,
                    Self.isValidBundleIdentifier(identifier),
                    let fileName = request.fileName,
                    let expectedDigest = request.sha256,
                    let fileURL = try transferFileURL(
                        named: fileName, expectedExtension: "zip"),
                    try Self.matchesSHA256(fileURL, expected: expectedDigest)
                else { throw ProviderError.invalidConfiguration }
                _ = try await session.restoreAppData(
                    bundleIdentifier: identifier, from: fileURL)
                return RemotePairingProviderResponse(
                    requestID: request.requestID,
                    succeeded: true,
                    state: "app-data-restored",
                    message: fileName)
            case .uninstallApplication:
                guard let identifier = request.bundleIdentifier,
                    Self.isValidBundleIdentifier(identifier)
                else { throw ProviderError.invalidConfiguration }
                try await session.uninstall(bundleIdentifier: identifier)
                return RemotePairingProviderResponse(
                    requestID: request.requestID,
                    succeeded: true,
                    state: "uninstalled"
                )
            }
        } catch {
            return RemotePairingProviderResponse(
                requestID: request.requestID,
                succeeded: false,
                state: "failed",
                message: error.localizedDescription
            )
        }
    }

    private func transferOutputFileURL(
        named fileName: String,
        expectedExtension: String
    ) throws -> URL? {
        let suffix = "." + expectedExtension
        guard fileName.lowercased().hasSuffix(suffix),
            let identifier = UUID(uuidString: String(fileName.dropLast(suffix.count))),
            let group = Bundle.main.object(
                forInfoDictionaryKey: "KagiApplicationGroupIdentifier"
            ) as? String, !group.isEmpty,
            let container = FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: group)
        else { return nil }
        let directory = container.appendingPathComponent("Transfers", isDirectory: true)
        let values = try directory.resourceValues(
            forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else { return nil }
        let fileURL = directory.appendingPathComponent(identifier.uuidString + suffix)
        guard
            fileURL.standardizedFileURL.deletingLastPathComponent()
                == directory.standardizedFileURL,
            !FileManager.default.fileExists(atPath: fileURL.path)
        else { return nil }
        return fileURL
    }

    private func transferFileURL(
        named fileName: String,
        expectedExtension: String
    ) throws -> URL? {
        let suffix = "." + expectedExtension
        guard fileName.lowercased().hasSuffix(suffix),
            let identifier = UUID(uuidString: String(fileName.dropLast(suffix.count))),
            let group = Bundle.main.object(
                forInfoDictionaryKey: "KagiApplicationGroupIdentifier"
            ) as? String, !group.isEmpty,
            let container = FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: group
            )
        else { return nil }

        let directory = container.appendingPathComponent("Transfers", isDirectory: true)
        let directoryValues = try directory.resourceValues(forKeys: [
            .isDirectoryKey, .isSymbolicLinkKey,
        ])
        guard directoryValues.isDirectory == true, directoryValues.isSymbolicLink != true else {
            return nil
        }
        let fileURL = directory.appendingPathComponent(identifier.uuidString + suffix)
        guard
            fileURL.standardizedFileURL.deletingLastPathComponent()
                == directory.standardizedFileURL
        else { return nil }
        let values = try fileURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else { return nil }
        return fileURL
    }

    private static func matchesSHA256(_ url: URL, expected: String) throws -> Bool {
        let normalized = expected.lowercased()
        guard normalized.utf8.count == 64,
            normalized.allSatisfy({ $0.isHexDigit })
        else { return false }
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard let size = attributes[.size] as? NSNumber,
            size.uint64Value > 0, size.uint64Value <= 2_000_000_000
        else { return false }

        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = CryptoKit.SHA256()
        while let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        let actual = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return actual == normalized
    }

    private static func isValidBundleIdentifier(_ value: String) -> Bool {
        guard !value.isEmpty, value.utf8.count <= 255,
            value == value.trimmingCharacters(in: .whitespacesAndNewlines),
            !value.contains("\\")
        else { return false }
        let components = value.split(separator: ".", omittingEmptySubsequences: false)
        guard components.count >= 2 else { return false }
        return components.allSatisfy { component in
            guard let first = component.first, first.isLetter || first == "_" else { return false }
            return component.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }
        }
    }

    /// Removes any partially installed IPv6 routes after failed startup or stop.
    /// This is idempotent and intentionally does not mask the original connection error.
    private func clearTunnelNetworkSettings() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            setTunnelNetworkSettings(nil) { _ in
                continuation.resume()
            }
        }
    }

    private func openAuthenticatedSession() async throws -> RemoteServiceDiscoveryDeviceSession {
        guard let tunnelProtocol = protocolConfiguration as? NETunnelProviderProtocol,
            let configuration = tunnelProtocol.providerConfiguration
        else { throw ProviderError.missingConfiguration }

        guard let deviceUDID = configuration[ConfigurationKey.deviceUDID] as? String,
            let serviceName = configuration[ConfigurationKey.serviceName] as? String,
            let serviceType = configuration[ConfigurationKey.serviceType] as? String,
            let serviceDomain = configuration[ConfigurationKey.serviceDomain] as? String,
            let configuredPeerIdentifier = configuration[ConfigurationKey.peerIdentifier] as? String,
            !deviceUDID.isEmpty, !serviceName.isEmpty,
            serviceType == DeviceDiscoveryService.remotePairingServiceType,
            !serviceDomain.isEmpty,
            deviceUDID.utf8.count <= 160, serviceName.utf8.count <= 100,
            serviceDomain.utf8.count <= 120,
            let configuredPeerUUID = UUID(uuidString: configuredPeerIdentifier)
        else { throw ProviderError.invalidConfiguration }

        let sharedStore: RemotePairingSharedCredentialStore
        do {
            sharedStore = try RemotePairingSharedCredentialStore()
        } catch {
            throw ProviderError.unavailableCredentials
        }

        let pairingRecord: PairingRecord
        let trustPin: RemotePairingPeerTrustPin
        do {
            pairingRecord = try sharedStore.loadPairingRecord(deviceUDID: deviceUDID)
            trustPin = try sharedStore.loadTrustPin(deviceUDID: deviceUDID)
        } catch {
            throw ProviderError.unavailableCredentials
        }
        guard pairingRecord.deviceUDID.caseInsensitiveCompare(deviceUDID) == .orderedSame,
            trustPin.deviceUDID.caseInsensitiveCompare(deviceUDID) == .orderedSame,
            let rsdPeerIdentifier = UUID(uuidString: trustPin.peerIdentifier),
            configuredPeerUUID == rsdPeerIdentifier
        else {
            throw ProviderError.invalidPeerIdentifier
        }

        let discovered = DiscoveredDevice(
            id: "\(serviceName)|\(serviceType)|\(serviceDomain)",
            serviceName: serviceName,
            serviceType: serviceType,
            domain: serviceDomain,
            peerIdentifier: configuredPeerIdentifier
        )
        let packetInterface = RemotePairingNetworkExtensionPacketInterface(flow: packetFlow)

        return try await RemotePairingDeviceSessionBootstrap.open(
            discoveredDevice: discovered,
            pairingRecord: pairingRecord,
            trustStore: sharedStore.trustStore(),
            packetInterface: packetInterface,
            configurePacketTunnel: { [weak self] info, outerCarrierIPv6Address in
                guard let self else { throw CancellationError() }
                let settings = try RemotePairingNetworkExtensionSettings.make(
                    from: info,
                    excludingIPv6Addresses: [outerCarrierIPv6Address].compactMap { $0 })
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    self.setTunnelNetworkSettings(settings) { error in
                        if let error {
                            continuation.resume(throwing: error)
                        } else {
                            continuation.resume(returning: ())
                        }
                    }
                }
            },
            rsdPeerIdentifier: rsdPeerIdentifier
        )
    }
}
