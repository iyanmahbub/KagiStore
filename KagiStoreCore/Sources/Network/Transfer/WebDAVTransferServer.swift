// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreMachO
@preconcurrency import Network

import KagiStoreMachO
import Foundation
import KagiFoundation
@preconcurrency import Network

/// Local `NWListener` HTTP/WebDAV console that accepts browser uploads and Finder/Files mounting.
public actor WebDAVTransferServer {
    /// Mutable server configuration captured at start time.
    public struct Configuration: Sendable, Equatable {
        public var port: UInt16?
        public var credentials: TransferCredentials?
        public var allowBrowserPortal: Bool
        public var maximumUploadBytes: Int64
        public var uploadDestination: TransferUploadDestination

        public init(
            port: UInt16? = nil,
            credentials: TransferCredentials? = nil,
            allowBrowserPortal: Bool = true,
            maximumUploadBytes: Int64 = 8_589_934_592,
            uploadDestination: TransferUploadDestination = .library
        ) {
            self.port = port
            self.credentials = credentials
            self.allowBrowserPortal = allowBrowserPortal
            self.maximumUploadBytes = maximumUploadBytes
            self.uploadDestination = uploadDestination
        }
    }

    public static let davCapabilities = "1, 2"

    let rootDirectory: URL
    let fileManager: FileManager
    let queue = DispatchQueue(label: "com.kagistore.webdav-transfer")
    var configuration: Configuration
    private var listener: NWListener?
    private var address: TransferServerAddress?
    private var startupContinuation: CheckedContinuation<UInt16, any Error>?

    public init(
        rootDirectory: URL,
        configuration: Configuration = Configuration(),
        fileManager: FileManager = .default
    ) {
        self.rootDirectory = rootDirectory.standardizedFileURL.resolvingSymlinksInPath()
        self.configuration = configuration
        self.fileManager = fileManager
    }

    /// Starts the WebDAV listener and returns the LAN mount URL.
    public func start() async throws -> URL {
        if let address, let url = address.url { return url }
        guard listener == nil else {
            throw KagiError.unavailable("The WebDAV server is already starting.")
        }
        try fileManager.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
        let networkListener: NWListener
        if let port = configuration.port, let requiredPort = NWEndpoint.Port(rawValue: port) {
            networkListener = try NWListener(using: .tcp, on: requiredPort)
        } else {
            networkListener = try NWListener(using: .tcp, on: .any)
        }
        listener = networkListener
        networkListener.newConnectionHandler = Self.newConnectionHandler(self)
        networkListener.stateUpdateHandler = Self.listenerStateHandler(self)

        let port: UInt16
        do {
            port = try await withCheckedThrowingContinuation { continuation in
                startupContinuation = continuation
                networkListener.start(queue: queue)
            }
        } catch {
            await stop()
            throw error
        }
        guard listener === networkListener else {
            throw KagiError.unavailable("The WebDAV listener stopped before becoming ready.")
        }
        let host = await Self.bestLANHost()
        let resolved = TransferServerAddress(host: host, port: port)
        guard let url = resolved.url else {
            await stop()
            throw KagiError.unavailable("The WebDAV server could not build a mount URL.")
        }
        address = resolved
        return url
    }

    public func stop() async {
        startupContinuation?.resume(throwing: KagiError.unavailable("The WebDAV server stopped before becoming ready."))
        startupContinuation = nil
        listener?.cancel()
        listener = nil
        address = nil
    }

    public func currentAddress() -> TransferServerAddress? {
        address
    }

    public func updateConfiguration(_ configuration: Configuration) {
        self.configuration = configuration
    }

    /// Finder and Files display the directory listing returned by PROPFIND at the root mount point.
    public func mountPathDescription() -> String {
        "http://\(address?.host ?? "kagistore.local"):\(address?.port ?? 8080)/"
    }

    private nonisolated static func newConnectionHandler(
        _ server: WebDAVTransferServer
    ) -> @Sendable (NWConnection) -> Void {
        { [weak server] connection in
            Task { await server?.serve(connection) }
        }
    }

    private nonisolated static func listenerStateHandler(
        _ server: WebDAVTransferServer
    ) -> @Sendable (NWListener.State) -> Void {
        { [weak server] state in
            Task { await server?.handleState(state) }
        }
    }

    private func handleState(_ state: NWListener.State) {
        switch state {
        case .ready:
            guard let port = listener?.port?.rawValue, let continuation = startupContinuation else { return }
            startupContinuation = nil
            continuation.resume(returning: port)
        case .failed(let error):
            startupContinuation?.resume(throwing: error)
            startupContinuation = nil
            listener = nil
            address = nil
        case .cancelled:
            if let continuation = startupContinuation {
                startupContinuation = nil
                continuation.resume(throwing: KagiError.unavailable("The WebDAV listener was cancelled."))
            }
            address = nil
        default:
            break
        }
    }

    nonisolated static func bestLANHost() async -> String {
        TransferHubServer.currentLANIPv4Address() ?? "127.0.0.1"
    }

    static func mimeType(for fileExtension: String) -> String {
        switch fileExtension.lowercased() {
        case "ipa", "dylib", "framework", "bundle", "appex", "kgbackup", "kagibackup", "mobileprovision":
            "application/octet-stream"
        case "deb": "application/vnd.debian.binary-package"
        case "p12": "application/x-pkcs12"
        case "plist": "application/xml"
        default: "application/octet-stream"
        }
    }

    static let emptyPropertyPatch = """
    <?xml version="1.0" encoding="utf-8"?>
    <d:multistatus xmlns:d="DAV:">
      <d:response><d:propstat><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>
    </d:multistatus>
    """
}
