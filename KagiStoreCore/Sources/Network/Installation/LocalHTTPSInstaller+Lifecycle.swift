// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreArchives
import KagiStoreMachO
@preconcurrency import Network
import Security
import Storage

import KagiStoreMachO
import Foundation
import KagiFoundation
import KagiStoreArchives
@preconcurrency import Network
import Security
import Storage

extension LocalHTTPSInstaller {
    func startExternalManifestIfAvailable(
        customEntitlementsAvailable: Bool,
        externalManifestURL: URL?
    ) throws -> LocalInstallationSession? {
        guard !customEntitlementsAvailable, let externalManifestURL else { return nil }
        return try startExternalManifestSession(externalManifestURL)
    }

    func startExternalManifestSession(_ url: URL) throws -> LocalInstallationSession {
        publish(.preparing)
        do {
            let session = try LocalInstallManifest.externalSession(for: url)
            publish(.externalManifest(manifestURL: session.manifestURL, installationURL: session.installationURL))
            return session
        } catch {
            publish(.failed(error.localizedDescription))
            throw error
        }
    }

    func validatedHost(_ host: String) throws -> String {
        guard let normalizedHost = LoopbackHTTPSHost.normalizedHost(host) else {
            throw KagiError.invalidInput(
                "Enter localhost, an IPv4 or IPv6 address, or a DNS host covered by the TLS identity."
            )
        }
        if let hostIssue = LoopbackHTTPSHost.validationIssue(for: normalizedHost) {
            throw KagiError.invalidInput(hostIssue)
        }
        return normalizedHost
    }

    func startLocalSession(
        ipaURL sourceIPA: URL,
        metadata: LocalInstallManifestMetadata,
        iconURL sourceIcon: URL?,
        host: String,
        requestedPort: UInt16?,
        sessionID: UUID
    ) async throws -> LocalInstallationSession {
        let clock = ContinuousClock()
        let started = clock.now
        await DiagnosticLogger.shared.record(
            domain: .files,
            operation: "local-https-install",
            stage: "asset-staging-started",
            severity: .trace,
            humanSummary: "Staging the signed package for local installation."
        )
        guard activeSessionID == sessionID else { throw CancellationError() }
        let directory = fileManager.temporaryDirectory
            .appendingPathComponent("KagiStore-Install-\(sessionID.uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        workDirectory = directory

        let staged = try stageAssets(from: sourceIPA, icon: sourceIcon, in: directory)
        ipaURL = staged.ipaURL
        iconURL = staged.iconURL
        let stagedBytes = (try? staged.ipaURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        await DiagnosticLogger.shared.record(
            domain: .files,
            operation: "local-https-install",
            stage: "assets-staged",
            severity: .info,
            humanSummary: "Installation package staging completed.",
            state: ["byteCount": String(stagedBytes), "hasIcon": String(staged.iconURL != nil)]
        )
        try Task.checkCancellation()
        guard activeSessionID == sessionID else { throw CancellationError() }
        let listeningPort = try await startListener(host: host, requestedPort: requestedPort, sessionID: sessionID)
        guard activeSessionID == sessionID else { throw CancellationError() }
        let session = try makeSession(
            metadata: metadata,
            host: host,
            port: listeningPort,
            stagedIcon: staged.iconURL
        )
        let duration = started.duration(to: clock.now).components
        let milliseconds = duration.seconds * 1_000
            + duration.attoseconds / 1_000_000_000_000_000
        await DiagnosticLogger.shared.record(
            domain: .files,
            operation: "local-https-install",
            stage: "manifest-ready",
            severity: .info,
            humanSummary: "Install manifest and secure handoff URL were generated.",
            state: [
                "host": session.serverURL?.host ?? "unknown",
                "port": String(listeningPort),
                "durationMilliseconds": String(milliseconds)
            ]
        )
        return session
    }

    func stageAssets(
        from sourceIPA: URL,
        icon sourceIcon: URL?,
        in directory: URL
    ) throws -> (ipaURL: URL, iconURL: URL?) {
        let stagedIPA = directory.appendingPathComponent("app.ipa")
        try fileManager.copyItem(at: sourceIPA, to: stagedIPA)
        let stagedIcon: URL?
        if let sourceIcon,
           sourceIcon.isFileURL,
           sourceIcon.pathExtension.lowercased() == "png",
           fileManager.fileExists(atPath: sourceIcon.path) {
            let destination = directory.appendingPathComponent("icon.png")
            try fileManager.copyItem(at: sourceIcon, to: destination)
            stagedIcon = destination
        } else {
            stagedIcon = try? LocalHTTPSIconExtractor.extract(
                from: sourceIPA,
                in: directory,
                fileManager: fileManager
            )
        }
        return (stagedIPA, stagedIcon)
    }

    func startListener(host: String, requestedPort: UInt16?, sessionID: UUID) async throws -> UInt16 {
        await DiagnosticLogger.shared.record(
            domain: .files,
            operation: "local-tls-listener",
            stage: "bind-started",
            severity: .trace,
            humanSummary: "Binding the local TLS installation listener.",
            state: ["host": host, "requestedPort": String(requestedPort ?? 0)]
        )
        try Task.checkCancellation()
        guard activeSessionID == sessionID else { throw CancellationError() }
        let identity: sec_identity_t
        if let suppliedIdentity {
            identity = suppliedIdentity
        } else {
            identity = try LocalHTTPSCertificateAuthority.identity(for: host)
        }
        let parameters = LocalHTTPSSupport.tlsParameters(identity: identity)
        let createdListener: NWListener
        if let requestedPort, let endpointPort = NWEndpoint.Port(rawValue: requestedPort) {
            createdListener = try NWListener(using: parameters, on: endpointPort)
        } else {
            createdListener = try NWListener(using: parameters, on: .any)
        }
        listener = createdListener
        let startupGate = LocalListenerStartupGate(timeout: startupTimeout)
        self.startupGate = startupGate
        createdListener.newConnectionHandler = LocalHTTPSInstallerNetworkCallbacks.newConnection(
            installer: self,
            sessionID: sessionID,
            registry: connectionRegistry,
            headerTimeout: clientIdleTimeout,
            queue: queue
        )
        createdListener.stateUpdateHandler = LocalHTTPSInstallerNetworkCallbacks.listenerState(
            installer: self,
            listener: createdListener,
            startupGate: startupGate
        )
        createdListener.start(queue: queue)
        let listeningPort = try await startupGate.waitForPort()
        guard activeSessionID == sessionID, listener === createdListener else {
            throw CancellationError()
        }
        await DiagnosticLogger.shared.record(
            domain: .files,
            operation: "local-tls-listener",
            stage: "bound",
            severity: .info,
            humanSummary: "Local TLS listener bound successfully.",
            state: ["host": host, "port": String(listeningPort)]
        )
        return listeningPort
    }

    func makeSession(
        metadata: LocalInstallManifestMetadata,
        host: String,
        port: UInt16,
        stagedIcon: URL?
    ) throws -> LocalInstallationSession {
        guard let serverURL = LocalHTTPSSupport.serverURL(host: host, port: port),
              let stagedIPAURL = URL(string: "\(serverURL.absoluteString)app.ipa"),
              let manifestURL = URL(string: "\(serverURL.absoluteString)manifest.plist") else {
            throw KagiError.invalidInput("Could not create the local HTTPS installation address.")
        }
        let stagedIconURL = stagedIcon.flatMap { _ in
            URL(string: "\(serverURL.absoluteString)icon.png")
        }
        manifestData = try LocalInstallManifest.data(
            metadata: metadata,
            ipaURL: stagedIPAURL,
            iconURL: stagedIconURL
        )
        let handoff = try LocalInstallManifest.installationURL(for: manifestURL)
        let session = LocalInstallationSession(
            serverURL: serverURL,
            manifestURL: manifestURL,
            installationURL: handoff
        )
        publish(.serving(manifestURL: manifestURL, installationURL: handoff))
        return session
    }
}

private enum LocalHTTPSInstallerNetworkCallbacks {
    nonisolated static func newConnection(
        installer: LocalHTTPSInstaller,
        sessionID: UUID,
        registry: LocalHTTPSConnectionRegistry,
        headerTimeout: Duration,
        queue: DispatchQueue
    ) -> @Sendable (NWConnection) -> Void {
        { [weak installer] connection in
            let cancellation = OneShotConnectionCancellation(connection)
            let timer = DispatchSource.makeTimerSource(queue: queue)
            let components = headerTimeout.components
            let totalNanoseconds = Double(components.seconds) * 1_000_000_000
                + Double(components.attoseconds) / 1_000_000_000
            let timeoutNanoseconds = totalNanoseconds >= Double(Int.max)
                ? Int.max
                : max(0, Int(totalNanoseconds))
            timer.schedule(deadline: .now() + .nanoseconds(timeoutNanoseconds))
            timer.setEventHandler {
                guard let expired = registry.expire(connection, sessionID: sessionID) else { return }
                LocalHTTPSConnectionRelease.finish(expired, installer: installer)
            }
            let entry = LocalHTTPSConnectionRegistry.Entry(
                sessionID: sessionID,
                connection: connection,
                cancellation: cancellation,
                deadline: timer
            )
            guard registry.register(entry) else {
                timer.cancel()
                timer.resume()
                cancellation.forceCancel()
                return
            }
            connection.stateUpdateHandler = { [weak installer] state in
                switch state {
                case .failed(_), .cancelled:
                    LocalHTTPSConnectionRelease.release(
                        connection,
                        cancellation: cancellation,
                        sessionID: sessionID,
                        registry: registry,
                        installer: installer
                    )
                default:
                    break
                }
            }
            timer.resume()
            Task { await installer?.serve(connection, sessionID: sessionID, cancellation: cancellation) }
        }
    }

    nonisolated static func listenerState(
        installer: LocalHTTPSInstaller,
        listener: NWListener,
        startupGate: LocalListenerStartupGate
    ) -> @Sendable (NWListener.State) -> Void {
        { [weak installer] state in
            Task {
                await installer?.handleListenerState(
                    state,
                    listener: listener,
                    startupGate: startupGate
                )
            }
        }
    }
}
