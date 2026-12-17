// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreArchives
@preconcurrency import Network
import Security
import Storage

/// Serves one signed IPA and its manifest over a TLS-protected local listener.
///
/// A caller-supplied identity remains supported; otherwise the device-only local CA issues a host
/// identity in Keychain. The public trust profile can be exported separately for manual installation.
public actor LocalHTTPSInstaller {
    let suppliedIdentity: sec_identity_t?
    let fileManager: FileManager
    let queue = DispatchQueue(label: "com.kagistore.installer.https")
    var listener: NWListener?
    var connectionCancellations: [ObjectIdentifier: OneShotConnectionCancellation] = [:]
    let connectionRegistry = LocalHTTPSConnectionRegistry()
    /// Synchronized snapshot backed directly by the registry's active connection set.
    var connections: [NWConnection] { connectionRegistry.activeConnections }
    var workDirectory: URL?
    var ipaURL: URL?
    var iconURL: URL?
    var manifestData: Data?
    var state: LocalInstallationState = .idle
    var continuations: [UUID: AsyncStream<LocalInstallationState>.Continuation] = [:]
    var startupGate: LocalListenerStartupGate?
    /// Identifies one local session so stale startup tasks cannot tear down a newer start.
    var activeSessionID: UUID?
    let startupTimeout: Duration
    /// Maximum time a connected client may take to finish one request header block.
    let clientIdleTimeout: Duration

    public init(
        identity: sending sec_identity_t? = nil,
        fileManager: FileManager = .default,
        startupTimeout: Duration = .seconds(15),
        clientIdleTimeout: Duration = .seconds(30)
    ) {
        self.suppliedIdentity = identity
        self.fileManager = fileManager
        self.startupTimeout = startupTimeout
        self.clientIdleTimeout = clientIdleTimeout
    }

    /// Returns state changes until the stream is cancelled.
    public func stateUpdates() -> AsyncStream<LocalInstallationState> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: LocalInstallationState.self)
        continuations[id] = continuation
        continuation.yield(state)
        continuation.onTermination = { @Sendable [weak self] _ in
            Task { await self?.removeContinuation(id) }
        }
        return stream
    }

    /// Starts a local HTTPS session, or uses an optional external-manifest fallback when supplied.
    public func start(
        ipaURL sourceIPA: URL,
        metadata: LocalInstallManifestMetadata,
        iconURL sourceIcon: URL? = nil,
        advertisedHost: String,
        port: UInt16? = nil,
        customEntitlementsAvailable: Bool = false,
        externalManifestURL: URL? = nil
    ) async throws -> LocalInstallationSession {
        guard activeSessionID == nil, listener == nil, workDirectory == nil else {
            throw KagiError.unavailable("An installation session is already active.")
        }
        let sessionID = UUID()
        activeSessionID = sessionID
        connectionRegistry.beginSession(sessionID)
        do {
            await DiagnosticLogger.shared.record(
                domain: .files,
                operation: "local-https-install",
                stage: "start-requested",
                severity: .info,
                humanSummary: "Local installation session start was requested."
            )
            if let externalSession = try await startExternalSessionIfAvailable(
                customEntitlementsAvailable: customEntitlementsAvailable,
                externalManifestURL: externalManifestURL
            ) {
                guard activeSessionID == sessionID else { throw CancellationError() }
                activeSessionID = nil
                return externalSession
            }
            try Task.checkCancellation()
            guard activeSessionID == sessionID else { throw CancellationError() }
            guard sourceIPA.isFileURL, fileManager.fileExists(atPath: sourceIPA.path) else {
                throw KagiError.invalidInput("Select an existing signed IPA before starting local installation.")
            }
            let normalizedHost = try validatedHost(advertisedHost)
            publish(.preparing)

            return try await startLocalSessionWithLogging(
                ipaURL: sourceIPA,
                metadata: metadata,
                iconURL: sourceIcon,
                host: normalizedHost,
                requestedPort: port,
                sessionID: sessionID
            )
        } catch {
            await stopSession(ifMatching: sessionID)
            throw error
        }
    }

    private func startExternalSessionIfAvailable(
        customEntitlementsAvailable: Bool,
        externalManifestURL: URL?
    ) async throws -> LocalInstallationSession? {
        guard let session = try startExternalManifestIfAvailable(
            customEntitlementsAvailable: customEntitlementsAvailable,
            externalManifestURL: externalManifestURL
        ) else { return nil }
        await DiagnosticLogger.shared.record(
            domain: .files,
            operation: "external-manifest",
            stage: "handoff-ready",
            severity: .info,
            humanSummary: "External installation manifest is ready.",
            state: ["host": session.manifestURL.host ?? "unknown"]
        )
        return session
    }

    private func startLocalSessionWithLogging(
        ipaURL: URL,
        metadata: LocalInstallManifestMetadata,
        iconURL: URL?,
        host: String,
        requestedPort: UInt16?,
        sessionID: UUID
    ) async throws -> LocalInstallationSession {
        do {
            let session = try await startLocalSession(
                ipaURL: ipaURL,
                metadata: metadata,
                iconURL: iconURL,
                host: host,
                requestedPort: requestedPort,
                sessionID: sessionID
            )
            await DiagnosticLogger.shared.record(
                domain: .files,
                operation: "local-https-install",
                stage: "ready",
                severity: .info,
                humanSummary: "Local TLS installation server is ready.",
                state: [
                    "host": session.serverURL?.host ?? "unknown",
                    "port": String(session.serverURL?.port ?? 0)
                ]
            )
            guard activeSessionID == sessionID else { throw CancellationError() }
            return session
        } catch {
            let nsError = error as NSError
            await DiagnosticLogger.shared.record(
                domain: .files,
                operation: "local-https-install",
                stage: "failed",
                severity: .error,
                errorCode: "\(nsError.domain):\(nsError.code)",
                humanSummary: "Local TLS installation server failed to start.",
                technicalDetail: error.localizedDescription
            )
            if activeSessionID == sessionID {
                publish(.failed(error.localizedDescription))
                await stopSession(ifMatching: sessionID)
            }
            throw error
        }
    }

    /// Stops the listener and deletes the session's temporary IPA and icon copies.
    public func stop() async {
        await stopSession(ifMatching: nil)
    }

    func stopSession(ifMatching expectedSessionID: UUID?) async {
        if let expectedSessionID, activeSessionID != expectedSessionID { return }
        activeSessionID = nil
        let gateToCancel = startupGate
        startupGate = nil
        let listenerToCancel = listener
        listener = nil
        let connectionsToCancel = connectionRegistry.stopSession(expectedSessionID: expectedSessionID)
        connectionCancellations.removeAll()
        let directoryToRemove = workDirectory
        workDirectory = nil
        manifestData = nil
        ipaURL = nil
        iconURL = nil
        listenerToCancel?.cancel()
        for entry in connectionsToCancel {
            entry.deadline?.cancel()
            entry.cancellation.forceCancel()
        }
        if let directoryToRemove {
            try? fileManager.removeItem(at: directoryToRemove)
        }
        publish(.stopped)
        await gateToCancel?.cancel()
        await DiagnosticLogger.shared.record(
            domain: .files,
            operation: "local-https-install",
            stage: "stopped",
            severity: .info,
            humanSummary: "Local TLS installation server stopped."
        )
    }

    public func currentState() -> LocalInstallationState {
        state
    }
}
