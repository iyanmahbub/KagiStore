// Copyright (c) KagiStore. All rights reserved.

import Archives
import Foundation
import KagiStoreDomain
import Security
import Storage
@preconcurrency import Network

/// Metadata used to build an over-the-air installation manifest.
public struct LocalInstallManifestMetadata: Sendable, Equatable {
    public let bundleIdentifier: String
    public let displayName: String
    public let version: String

    public init(bundleIdentifier: String, displayName: String, version: String) {
        self.bundleIdentifier = bundleIdentifier
        self.displayName = displayName
        self.version = version
    }
}

/// Builds the property list consumed by the iOS `itms-services` installer.
public enum LocalInstallManifest {
    public enum ManifestError: Error, Equatable {
        case invalidMetadata
        case invalidURL
        case invalidPropertyList
    }

    public static func propertyList(
        metadata: LocalInstallManifestMetadata,
        ipaURL: URL,
        iconURL: URL? = nil
    ) throws -> [String: Any] {
        guard !metadata.bundleIdentifier.isEmpty,
              !metadata.displayName.isEmpty,
              !metadata.version.isEmpty else {
            throw ManifestError.invalidMetadata
        }
        guard isHTTPS(ipaURL), iconURL.map(isHTTPS) ?? true else {
            throw ManifestError.invalidURL
        }

        var assets: [[String: String]] = [[
            "kind": "software-package",
            "url": ipaURL.absoluteString
        ]]
        if let iconURL {
            assets.append(["kind": "display-image", "url": iconURL.absoluteString])
            assets.append(["kind": "full-size-image", "url": iconURL.absoluteString])
        }

        return [
            "items": [[
                "assets": assets,
                "metadata": [
                    "bundle-identifier": metadata.bundleIdentifier,
                    "bundle-version": metadata.version,
                    "kind": "software",
                    "title": metadata.displayName
                ]
            ]]
        ]
    }

    public static func data(
        metadata: LocalInstallManifestMetadata,
        ipaURL: URL,
        iconURL: URL? = nil
    ) throws -> Data {
        let plist = try propertyList(metadata: metadata, ipaURL: ipaURL, iconURL: iconURL)
        do {
            return try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        } catch {
            throw ManifestError.invalidPropertyList
        }
    }

    public static func installationURL(for manifestURL: URL) throws -> URL {
        guard isHTTPS(manifestURL) else { throw ManifestError.invalidURL }
        guard var components = URLComponents(string: "itms-services://") else {
            throw ManifestError.invalidURL
        }
        components.queryItems = [
            URLQueryItem(name: "action", value: "download-manifest"),
            URLQueryItem(name: "url", value: manifestURL.absoluteString)
        ]
        guard let url = components.url else { throw ManifestError.invalidURL }
        return url
    }

    public static func externalSession(for manifestURL: URL) throws -> LocalInstallationSession {
        let installationURL = try installationURL(for: manifestURL)
        return LocalInstallationSession(
            serverURL: nil,
            manifestURL: manifestURL,
            installationURL: installationURL
        )
    }

    private static func isHTTPS(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host != nil
    }
}

/// Observable progress for an iOS over-the-air installation handoff.
public enum LocalInstallationState: Sendable, Equatable {
    case idle
    case preparing
    case serving(manifestURL: URL, installationURL: URL)
    case externalManifest(manifestURL: URL, installationURL: URL)
    case manifestRequested
    case ipaRequested
    case ipaServed
    case stopped
    case failed(String)
}

/// A prepared local installation session. `serverURL` is nil for an external-manifest fallback.
public struct LocalInstallationSession: Sendable, Equatable {
    public let serverURL: URL?
    public let manifestURL: URL
    public let installationURL: URL

    public init(serverURL: URL?, manifestURL: URL, installationURL: URL) {
        self.serverURL = serverURL
        self.manifestURL = manifestURL
        self.installationURL = installationURL
    }
}

/// Serves one signed IPA and its manifest over a TLS-protected local listener.
///
/// The caller supplies a `SecIdentity` created from an explicitly provisioned certificate and private key.
/// No private key or certificate is downloaded or embedded by this package.
public actor LocalHTTPSInstaller {
    private let identity: sec_identity_t
    private let fileManager: FileManager
    private let queue = DispatchQueue(label: "com.kagistore.installer.https")
    private var listener: NWListener?
    private var workDirectory: URL?
    private var ipaURL: URL?
    private var iconURL: URL?
    private var manifestData: Data?
    private var state: LocalInstallationState = .idle
    private var continuations: [UUID: AsyncStream<LocalInstallationState>.Continuation] = [:]
    private var startupContinuation: CheckedContinuation<UInt16, Error>?
    private var advertisedHost = ""

    public init(identity: sec_identity_t, fileManager: FileManager = .default) {
        self.identity = identity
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

    /// Starts a session. When custom entitlements are unavailable, an HTTPS-hosted external manifest is required.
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
        if !customEntitlementsAvailable {
            publish(.preparing)
            guard let externalManifestURL else {
                let message = "An externally hosted manifest is required for this signing configuration."
                publish(.failed(message))
                throw KagiError.unavailable(message)
            }
            do {
                let session = try LocalInstallManifest.externalSession(for: externalManifestURL)
                publish(.externalManifest(manifestURL: session.manifestURL, installationURL: session.installationURL))
                return session
            } catch {
                publish(.failed(error.localizedDescription))
                throw error
            }
        }
        guard sourceIPA.isFileURL, fileManager.fileExists(atPath: sourceIPA.path) else {
            throw KagiError.invalidInput("Select an existing signed IPA before starting local installation.")
        }
        guard let normalizedHost = LoopbackHTTPSHost.normalizedHost(advertisedHost) else {
            throw KagiError.invalidInput("Enter a fully qualified DNS host name covered by the TLS identity.")
        }
        if let hostIssue = LoopbackHTTPSHost.validationIssue(for: normalizedHost) {
            throw KagiError.invalidInput(hostIssue)
        }
        publish(.preparing)

        let directory = fileManager.temporaryDirectory
            .appendingPathComponent("KagiStore-Install-\(UUID().uuidString)", isDirectory: true)
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            workDirectory = directory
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
                stagedIcon = try? embeddedPNGIcon(from: sourceIPA, in: directory)
            }

            ipaURL = stagedIPA
            iconURL = stagedIcon
            self.advertisedHost = normalizedHost

            let parameters = tlsParameters()
            let createdListener: NWListener
            if let port, let requestedPort = NWEndpoint.Port(rawValue: port) {
                createdListener = try NWListener(using: parameters, on: requestedPort)
            } else {
                createdListener = try NWListener(using: parameters, on: .any)
            }
            listener = createdListener
            createdListener.newConnectionHandler = { [weak self] connection in
                Task { await self?.serve(connection) }
            }
            createdListener.stateUpdateHandler = { [weak self] listenerState in
                Task { await self?.handleListenerState(listenerState) }
            }
            let listeningPort = try await withCheckedThrowingContinuation { continuation in
                startupContinuation = continuation
                createdListener.start(queue: queue)
            }
            guard listener === createdListener else {
                throw KagiError.unavailable("The local HTTPS listener stopped before its address was resolved.")
            }

            guard let serverURL = Self.serverURL(host: normalizedHost, port: listeningPort),
                  let stagedIPAURL = URL(string: "\(serverURL.absoluteString)app.ipa") else {
                throw KagiError.invalidInput("Could not create a local HTTPS installation address.")
            }
            let stagedIconURL = stagedIcon.flatMap { _ in URL(string: "\(serverURL.absoluteString)icon.png") }
            let localManifestURL = URL(string: "\(serverURL.absoluteString)manifest.plist")
            guard let localManifestURL else {
                throw KagiError.invalidInput("Could not create the installation manifest address.")
            }
            manifestData = try LocalInstallManifest.data(
                metadata: metadata,
                ipaURL: stagedIPAURL,
                iconURL: stagedIconURL
            )
            let handoff = try LocalInstallManifest.installationURL(for: localManifestURL)
            let session = LocalInstallationSession(
                serverURL: serverURL,
                manifestURL: localManifestURL,
                installationURL: handoff
            )
            publish(.serving(manifestURL: localManifestURL, installationURL: handoff))
            return session
        } catch {
            await stop()
            publish(.failed(error.localizedDescription))
            throw error
        }
    }

    /// Stops the listener and deletes the session's temporary IPA and icon copies.
    public func stop() async {
        startupContinuation?.resume(throwing: KagiError.unavailable("The local HTTPS listener stopped before becoming ready."))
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

    private func embeddedPNGIcon(from archiveURL: URL, in directory: URL) throws -> URL? {
        let extractionDirectory = directory.appendingPathComponent("IconInspection", isDirectory: true)
        defer { try? fileManager.removeItem(at: extractionDirectory) }
        try ZipArchiveService.extractArchive(at: archiveURL, to: extractionDirectory, fileManager: fileManager)
        guard let appDirectory = extractionDirectory.firstPayloadAppBundle(fileManager: fileManager) else {
            return nil
        }
        let infoURL = appDirectory.appendingPathComponent("Info.plist")
        guard let infoData = try? Data(contentsOf: infoURL),
              let propertyList = try? PropertyListSerialization.propertyList(from: infoData, options: [], format: nil),
              let info = propertyList as? [String: Any] else {
            return nil
        }

        var iconNames = info["CFBundleIconFiles"] as? [String] ?? []
        for iconKey in ["CFBundleIcons", "CFBundleIcons~ipad"] {
            guard let icons = info[iconKey] as? [String: Any],
                  let primaryIcon = icons["CFBundlePrimaryIcon"] as? [String: Any],
                  let files = primaryIcon["CFBundleIconFiles"] as? [String] else {
                continue
            }
            iconNames.append(contentsOf: files)
        }
        let orderedNames = Array(Set(iconNames)).sorted { lhs, rhs in
            let lhsScale = iconScale(lhs)
            let rhsScale = iconScale(rhs)
            return lhsScale == rhsScale
                ? lhs.localizedStandardCompare(rhs) == .orderedAscending
                : lhsScale > rhsScale
        }
        for name in orderedNames {
            let components = name.split(separator: "/", omittingEmptySubsequences: false)
            let namedURL = URL(fileURLWithPath: name)
            let fileExtension = namedURL.pathExtension.lowercased()
            guard !components.isEmpty,
                  !components.contains(where: { $0 == "." || $0 == ".." }),
                  !name.hasPrefix("/"),
                  fileExtension.isEmpty || fileExtension == "png" else {
                continue
            }
            var candidate = appDirectory.appendingPathComponent(name)
            if fileExtension.isEmpty {
                candidate.appendPathExtension("png")
            }
            candidate = candidate.standardizedFileURL
            guard candidate.path.hasPrefix(appDirectory.standardizedFileURL.path + "/"),
                  fileManager.fileExists(atPath: candidate.path) else {
                continue
            }
            let destination = directory.appendingPathComponent("icon.png")
            try fileManager.copyItem(at: candidate, to: destination)
            return destination
        }
        return nil
    }

    private func iconScale(_ name: String) -> Int {
        if name.contains("@3x") { return 3 }
        if name.contains("@2x") { return 2 }
        return 1
    }

    private func tlsParameters() -> NWParameters {
        let tlsOptions = NWProtocolTLS.Options()
        sec_protocol_options_set_min_tls_protocol_version(
            tlsOptions.securityProtocolOptions,
            .TLSv12
        )
        sec_protocol_options_set_local_identity(tlsOptions.securityProtocolOptions, identity)
        return NWParameters(tls: tlsOptions, tcp: NWProtocolTCP.Options())
    }

    private func handleListenerState(_ listenerState: NWListener.State) {
        switch listenerState {
        case .ready:
            guard let port = listener?.port?.rawValue,
                  let continuation = startupContinuation else { return }
            startupContinuation = nil
            continuation.resume(returning: port)
        case .failed(let error):
            startupContinuation?.resume(throwing: error)
            startupContinuation = nil
            publish(.failed(error.localizedDescription))
        case .cancelled:
            if let continuation = startupContinuation {
                startupContinuation = nil
                continuation.resume(throwing: KagiError.unavailable("The local HTTPS listener was cancelled."))
            }
        default:
            break
        }
    }

    private func serve(_ connection: NWConnection) async {
        connection.start(queue: queue)
        defer { connection.cancel() }
        do {
            let requestData = try await receiveRequest(connection)
            guard let requestLine = String(data: requestData, encoding: .utf8)?.components(separatedBy: "\r\n").first else {
                try await send(status: 400, contentType: "text/plain", body: Data("Bad request".utf8), over: connection)
                return
            }
            let fields = requestLine.split(separator: " ")
            guard fields.count >= 2, fields[0] == "GET" else {
                try await send(status: 405, contentType: "text/plain", body: Data("Method not allowed".utf8), over: connection)
                return
            }
            let path = String(fields[1]).split(separator: "?", maxSplits: 1).first.map(String.init) ?? "/"
            switch path {
            case "/manifest.plist":
                publish(.manifestRequested)
                guard let manifestData else {
                    try await send(status: 404, contentType: "text/plain", body: Data("Not found".utf8), over: connection)
                    return
                }
                try await send(status: 200, contentType: "application/xml", body: manifestData, over: connection)
            case "/app.ipa":
                publish(.ipaRequested)
                guard let ipaURL else {
                    try await send(status: 404, contentType: "text/plain", body: Data("Not found".utf8), over: connection)
                    return
                }
                let attributes = try fileManager.attributesOfItem(atPath: ipaURL.path)
                let contentLength = (attributes[.size] as? NSNumber)?.intValue ?? 0
                try await sendHeaders(
                    status: 200,
                    contentType: "application/octet-stream",
                    contentLength: contentLength,
                    over: connection
                )
                let handle = try FileHandle(forReadingFrom: ipaURL)
                defer { try? handle.close() }
                while let chunk = try handle.read(upToCount: 64 * 1024), !chunk.isEmpty {
                    try await sendData(chunk, over: connection)
                }
                publish(.ipaServed)
            case "/icon.png":
                guard let iconURL else {
                    try await send(status: 404, contentType: "text/plain", body: Data("Not found".utf8), over: connection)
                    return
                }
                try await send(status: 200, contentType: "image/png", body: Data(contentsOf: iconURL), over: connection)
            default:
                try await send(status: 404, contentType: "text/plain", body: Data("Not found".utf8), over: connection)
            }
        } catch {
            publish(.failed(error.localizedDescription))
        }
    }

    private func receiveRequest(_ connection: NWConnection) async throws -> Data {
        var received = Data()
        while received.range(of: Data("\r\n\r\n".utf8)) == nil {
            let chunk = try await receiveChunk(connection)
            received.append(chunk)
            guard received.count <= 32_768 else {
                throw KagiError.invalidInput("The HTTP request headers exceeded the configured limit.")
            }
        }
        return received
    }

    private func receiveChunk(_ connection: NWConnection) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { data, _, isComplete, error in
                if let error {
                    continuation.resume(throwing: error)
                } else if let data, !data.isEmpty {
                    continuation.resume(returning: data)
                } else if isComplete {
                    continuation.resume(throwing: KagiError.unavailable("The client closed the connection."))
                } else {
                    continuation.resume(throwing: KagiError.unavailable("The client sent an empty request chunk."))
                }
            }
        }
    }

    private func send(status: Int, contentType: String, body: Data, over connection: NWConnection) async throws {
        try await sendHeaders(status: status, contentType: contentType, contentLength: body.count, over: connection)
        if !body.isEmpty {
            try await sendData(body, over: connection)
        }
    }

    private func sendHeaders(
        status: Int,
        contentType: String,
        contentLength: Int,
        over connection: NWConnection
    ) async throws {
        let reason: String
        switch status {
        case 200: reason = "OK"
        case 404: reason = "Not Found"
        case 405: reason = "Method Not Allowed"
        default: reason = "Bad Request"
        }
        let headers = Data(
            "HTTP/1.1 \(status) \(reason)\r\nContent-Type: \(contentType)\r\nContent-Length: \(contentLength)\r\nConnection: close\r\n\r\n".utf8
        )
        try await sendData(headers, over: connection)
    }

    private func sendData(_ data: Data, over connection: NWConnection) async throws {
        try await withCheckedThrowingContinuation { continuation in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            })
        }
    }

    private func publish(_ newState: LocalInstallationState) {
        state = newState
        for continuation in continuations.values {
            continuation.yield(newState)
        }
    }

    private func removeContinuation(_ id: UUID) {
        continuations[id] = nil
    }

    private static func serverURL(host: String, port: UInt16) -> URL? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.port = Int(port)
        components.path = "/"
        return components.url
    }
}
