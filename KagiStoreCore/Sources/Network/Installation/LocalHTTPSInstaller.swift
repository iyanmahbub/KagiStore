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
    var workDirectory: URL?
    var ipaURL: URL?
    var iconURL: URL?
    var manifestData: Data?
    var state: LocalInstallationState = .idle
    var continuations: [UUID: AsyncStream<LocalInstallationState>.Continuation] = [:]
    var startupContinuation: CheckedContinuation<UInt16, any Error>?

    public init(identity: sending sec_identity_t? = nil, fileManager: FileManager = .default) {
        self.suppliedIdentity = identity
        self.fileManager = fileManager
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
        guard listener == nil, workDirectory == nil else {
            throw KagiError.unavailable("An installation session is already active.")
        }
        if let externalSession = try startExternalManifestIfAvailable(
            customEntitlementsAvailable: customEntitlementsAvailable,
            externalManifestURL: externalManifestURL
        ) {
            return externalSession
        }
        guard sourceIPA.isFileURL, fileManager.fileExists(atPath: sourceIPA.path) else {
            throw KagiError.invalidInput("Select an existing signed IPA before starting local installation.")
        }
        let normalizedHost = try validatedHost(advertisedHost)
        publish(.preparing)

        do {
            return try await startLocalSession(
                ipaURL: sourceIPA,
                metadata: metadata,
                iconURL: sourceIcon,
                host: normalizedHost,
                requestedPort: port
            )
        } catch {
            await stop()
            publish(.failed(error.localizedDescription))
            throw error
        }
    }

    /// Stops the listener and deletes the session's temporary IPA and icon copies.
    public func stop() async {
        startupContinuation?.resume(
            throwing: KagiError.unavailable("The local HTTPS listener stopped before becoming ready.")
        )
        startupContinuation = nil
        listener?.cancel()
        listener = nil
        manifestData = nil
        ipaURL = nil
        iconURL = nil
        if let workDirectory {
            try? fileManager.removeItem(at: workDirectory)
            self.workDirectory = nil
        }
        publish(.stopped)
    }

    public func currentState() -> LocalInstallationState {
        state
    }
}
