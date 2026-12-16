// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreMachO
@preconcurrency import Network
import Storage

import KagiStoreMachO
import Foundation
import KagiFoundation
@preconcurrency import Network
import Storage

/// Thread-safe Wi-Fi upload portal and RFC 4918 WebDAV server.
public actor TransferHubServer: TransferServerProviding {
    public static let allowedExtensions: Set<String> = [
        "ipa", "deb", "dylib", "framework", "bundle", "appex",
        "kgbackup", "kagibackup", "p12", "mobileprovision"
    ]

    let libraryDirectory: URL
    let tweakVaultDirectory: URL?
    var rootDirectory: URL
    var selectedDestination: TransferUploadDestination = .library
    let fileManager: FileManager
    let queue = DispatchQueue(label: "com.kagistore.transfer-hub")
    let maximumHeaderBytes: Int
    let maximumUploadBytes: Int64
    var credentials: TransferCredentials?
    private var listener: NWListener?
    private var address: TransferServerAddress?
    private var startupContinuation: CheckedContinuation<UInt16, any Error>?

    public init(
        rootDirectory: URL,
        tweakVaultDirectory: URL? = nil,
        credentials: TransferCredentials? = nil,
        fileManager: FileManager = .default,
        maximumHeaderBytes: Int = 32_768,
        maximumUploadBytes: Int64 = 8_589_934_592
    ) {
        let libraryRoot = rootDirectory.standardizedFileURL
        self.libraryDirectory = libraryRoot
        self.tweakVaultDirectory = tweakVaultDirectory?.standardizedFileURL
        self.rootDirectory = libraryRoot
        self.credentials = credentials
        self.fileManager = fileManager
        self.maximumHeaderBytes = max(1_024, maximumHeaderBytes)
        self.maximumUploadBytes = max(1, maximumUploadBytes)
    }

    /// Starts the server on an ephemeral TCP port and returns its browser-facing URL.
    public func start() async throws -> URL {
        if listener != nil {
            if let existingURL = address?.url { return existingURL }
            throw KagiError.unavailable("The transfer server is already starting.")
        }
        try fileManager.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
        let networkListener = try NWListener(using: .tcp, on: .any)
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
            throw KagiError.unavailable("The transfer listener stopped before its address was resolved.")
        }
        guard let host = Self.lanIPv4Address() else {
            await stop()
            throw KagiError.unavailable("Connect to a local Wi-Fi network before starting the transfer server.")
        }
        let resolvedAddress = TransferServerAddress(host: host, port: port)
        guard let serverURL = resolvedAddress.url else {
            await stop()
            throw KagiError.unavailable("The transfer server could not create a local network URL.")
        }
        address = resolvedAddress
        return serverURL
    }

    public func stop() async {
        startupContinuation?
            .resume(throwing: KagiError.unavailable("The transfer server stopped before becoming ready."))
        startupContinuation = nil
        listener?.cancel()
        listener = nil
        address = nil
    }

    public func setCredentials(_ newCredentials: TransferCredentials?) {
        credentials = newCredentials
    }

    /// Selects the isolated upload root; changing destinations while listening is rejected.
    public func setDestination(_ destination: TransferUploadDestination) throws {
        guard listener == nil else {
            throw KagiError.unavailable("Stop the transfer server before changing its upload destination.")
        }
        switch destination {
        case .library:
            rootDirectory = libraryDirectory
        case .tweakVault:
            guard let tweakVaultDirectory else {
                throw KagiError.unavailable("The Tweak Vault upload destination is not configured.")
            }
            rootDirectory = tweakVaultDirectory
        }
        selectedDestination = destination
    }

    public func currentDestination() -> TransferUploadDestination {
        selectedDestination
    }

    public func supportedUploadExtensions() -> [String] {
        selectedDestination.allowedExtensions.sorted()
    }

    public func currentAddress() -> TransferServerAddress? {
        address
    }

    public func requiresAuthentication() -> Bool {
        credentials != nil
    }

    private nonisolated static func newConnectionHandler(
        _ server: TransferHubServer
    ) -> @Sendable (NWConnection) -> Void {
        { [weak server] connection in
            Task { await server?.serve(connection) }
        }
    }

    private nonisolated static func listenerStateHandler(
        _ server: TransferHubServer
    ) -> @Sendable (NWListener.State) -> Void {
        { [weak server] state in
            Task { await server?.handleListenerState(state) }
        }
    }

    private func handleListenerState(_ state: NWListener.State) {
        switch state {
        case .ready:
            guard let port = listener?.port?.rawValue,
                  let continuation = startupContinuation else { return }
            startupContinuation = nil
            continuation.resume(returning: port)
        case .failed(let error):
            startupContinuation?.resume(throwing: error)
            startupContinuation = nil
            address = nil
            listener = nil
        case .cancelled:
            if let continuation = startupContinuation {
                startupContinuation = nil
                continuation.resume(throwing: KagiError.unavailable("The transfer listener was cancelled."))
            }
            address = nil
        default:
            break
        }
    }
}
