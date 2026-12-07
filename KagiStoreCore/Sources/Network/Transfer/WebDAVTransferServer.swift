// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreDomain
@preconcurrency import Network

/// Local `NWListener` HTTP/WebDAV console that accepts browser uploads and Finder/Files mounting.
public actor WebDAVTransferServer {
    /// Mutable server configuration captured at start time.
    public struct Configuration: Sendable, Equatable {
        public var port: UInt16?
        public var credentials: TransferCredentials?
        public var allowBrowserPortal: Bool
        public var maximumUploadBytes: Int64

        public init(
            port: UInt16? = nil,
            credentials: TransferCredentials? = nil,
            allowBrowserPortal: Bool = true,
            maximumUploadBytes: Int64 = 8_589_934_592
        ) {
            self.port = port
            self.credentials = credentials
            self.allowBrowserPortal = allowBrowserPortal
            self.maximumUploadBytes = maximumUploadBytes
        }
    }

    public static let davCapabilities = "1, 2"

    private let rootDirectory: URL
    private let fileManager: FileManager
    private let queue = DispatchQueue(label: "com.kagistore.webdav-transfer")
    private var configuration: Configuration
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
        networkListener.newConnectionHandler = { [weak self] connection in
            Task { await self?.serve(connection) }
        }
        networkListener.stateUpdateHandler = { [weak self] state in
            Task { await self?.handleState(state) }
        }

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

    private func serve(_ connection: NWConnection) async {
        connection.start(queue: queue)
        defer { connection.cancel() }
        do {
            let (request, body) = try await readRequest(from: connection)
            let target = try TransferPathGuard(root: rootDirectory).resolve(request.target)
            if !TransferAuthentication.isAuthorized(request, credentials: configuration.credentials) {
                try await respond(
                    status: 401,
                    headers: ["WWW-Authenticate": "Basic realm=\"KagiStore WebDAV\""],
                    body: Data("Authentication required".utf8),
                    over: connection
                )
                return
            }
            try await dispatch(request, target: target, body: body, over: connection)
        } catch let failure as HTTPFailure {
            try? await respond(status: failure.status, body: Data(failure.message.utf8), over: connection)
        } catch {
            try? await respond(status: 500, body: Data("WebDAV request failed".utf8), over: connection)
        }
    }

    private func dispatch(
        _ request: HTTPRequestHead,
        target: TransferPathGuard.ResolvedTarget,
        body: Data,
        over connection: NWConnection
    ) async throws {
        switch request.method {
        case "OPTIONS":
            try await respond(status: 200, headers: [
                "DAV": Self.davCapabilities,
                "MS-Author-Via": "DAV",
                "Allow": "OPTIONS, GET, HEAD, PROPFIND, PROPPATCH, PUT, DELETE, MKCOL, COPY, MOVE"
            ], body: Data(), over: connection)
        case "PROPFIND":
            let depth = Int(request.header("depth") ?? "1") ?? 1
            guard depth == 0 || depth == 1 else {
                try await respond(status: 403, body: Data("Only depth 0 and 1 are supported".utf8), over: connection)
                return
            }
            let xml: String
            do {
                xml = try WebDAVResponseBuilder.propfindXML(rootDirectory: rootDirectory, relativePath: target.relativePath, depth: depth)
            } catch WebDAVResponseBuilder.ResponseError.missingResource {
                try await respond(status: 404, body: Data("Not found".utf8), over: connection)
                return
            }
            try await respond(
                status: 207,
                headers: ["Content-Type": "application/xml; charset=utf-8", "DAV": Self.davCapabilities],
                body: Data(xml.utf8),
                over: connection
            )
        case "PROPPATCH":
            // Metadata is not persisted; acknowledging keeps Finder mount probing quiet.
            try await respond(
            status: 207,
            headers: ["Content-Type": "application/xml; charset=utf-8"],
            body: Data(Self.emptyPropertyPatch.utf8),
            over: connection
        )
        case "GET", "HEAD":
            try await sendFile(target, headOnly: request.method == "HEAD", over: connection)
        case "PUT":
            try await storeUpload(request, target: target, initialBody: body, over: connection)
        case "DELETE":
            guard target.relativePath != "" else {
                try await respond(status: 403, body: Data("The mount root cannot be deleted".utf8), over: connection)
                return
            }
            guard fileManager.fileExists(atPath: target.url.path) else {
                try await respond(status: 404, body: Data("Not found".utf8), over: connection)
                return
            }
            try fileManager.removeItem(at: target.url)
            try await respond(status: 204, body: Data(), over: connection)
        case "MKCOL":
            guard !fileManager.fileExists(atPath: target.url.path) else {
                try await respond(status: 405, body: Data("Collection exists".utf8), over: connection)
                return
            }
            try fileManager.createDirectory(at: target.url, withIntermediateDirectories: true)
            try await respond(status: 201, body: Data(), over: connection)
        case "MOVE", "COPY":
            try await copyOrMove(request, source: target, isCopy: request.method == "COPY", over: connection)
        default:
            try await respond(status: 405, body: Data("Unsupported method".utf8), over: connection)
        }
    }

    private func storeUpload(
        _ request: HTTPRequestHead,
        target: TransferPathGuard.ResolvedTarget,
        initialBody: Data,
        over connection: NWConnection
    ) async throws {
        guard let lengthText = request.header("content-length"),
              let length = Int64(lengthText), length >= 0 else {
            throw HTTPFailure(status: 411, message: "A Content-Length header is required")
        }
        guard length <= configuration.maximumUploadBytes else {
            throw HTTPFailure(status: 413, message: "Upload exceeds the configured size limit")
        }
        let fileName = target.components.last.map { URL(fileURLWithPath: $0).lastPathComponent } ?? ""
        guard !fileName.isEmpty, !fileName.hasPrefix(".") else {
            throw HTTPFailure(status: 400, message: "A visible file name is required")
        }
        guard TransferHubServer.allowedExtensions.contains(URL(fileURLWithPath: fileName).pathExtension.lowercased()) else {
            throw HTTPFailure(status: 415, message: "Unsupported file type")
        }
        let destination = target.url
        try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        let existed = fileManager.fileExists(atPath: destination.path)
        let temporary = rootDirectory.appendingPathComponent(".dav-upload-\(UUID().uuidString)")
        guard fileManager.createFile(atPath: temporary.path, contents: nil) else {
            throw HTTPFailure(status: 500, message: "Could not stage the upload")
        }
        do {
            let handle = try FileHandle(forWritingTo: temporary)
            defer { try? handle.close() }
            var remaining = length
            if !initialBody.isEmpty {
                let chunk = Data(initialBody.prefix(Int(min(Int64(initialBody.count), remaining))))
                try handle.write(contentsOf: chunk)
                remaining -= Int64(chunk.count)
            }
            while remaining > 0 {
                let chunk = try await readChunk(from: connection)
                let slice = chunk.count > remaining ? Data(chunk.prefix(Int(remaining))) : chunk
                try handle.write(contentsOf: slice)
                remaining -= Int64(slice.count)
            }
            try handle.close()
            if fileManager.fileExists(atPath: destination.path) {
                try fileManager.removeItem(at: destination)
            }
            try fileManager.moveItem(at: temporary, to: destination)
        } catch {
            try? fileManager.removeItem(at: temporary)
            throw error
        }
        try await respond(status: existed ? 204 : 201, body: Data(), over: connection)
    }

    private func sendFile(_ target: TransferPathGuard.ResolvedTarget, headOnly: Bool, over connection: NWConnection) async throws {
        if target.relativePath.isEmpty {
            guard configuration.allowBrowserPortal else {
                try await respond(status: 404, body: Data("Not found".utf8), over: connection)
                return
            }
            let html = Data(WebDAVTransferServer.portalHTML(files: (try? fileManager.contentsOfDirectory(atPath: rootDirectory.path)) ?? []).utf8)
            try await respond(
                status: 200,
                headers: ["Content-Type": "text/html; charset=utf-8"],
                body: headOnly ? Data() : html,
                contentLength: html.count,
                over: connection
            )
            return
        }
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: target.url.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            try await respond(status: 404, body: Data("Not found".utf8), over: connection)
            return
        }
        let attributes = try fileManager.attributesOfItem(atPath: target.url.path)
        let size = (attributes[.size] as? NSNumber)?.intValue ?? 0
        let headers = ["Content-Type": Self.mimeType(for: target.url.pathExtension)]
        guard !headOnly else {
            try await send(
                HTTPResponseWriter.data(status: 200, headers: headers, body: Data(), contentLength: size),
                over: connection
            )
            return
        }
        try await send(HTTPResponseWriter.data(status: 200, headers: headers, body: Data(), contentLength: size), over: connection)
        let handle = try FileHandle(forReadingFrom: target.url)
        defer { try? handle.close() }
        while let chunk = try handle.read(upToCount: 128 * 1024), !chunk.isEmpty {
            try await send(chunk, over: connection)
        }
    }

    private func copyOrMove(
        _ request: HTTPRequestHead,
        source: TransferPathGuard.ResolvedTarget,
        isCopy: Bool,
        over connection: NWConnection
    ) async throws {
        guard source.relativePath != "",
              fileManager.fileExists(atPath: source.url.path),
              let destinationHeader = request.header("destination"),
              let destination = try? TransferPathGuard(root: rootDirectory).resolve(destinationHeader),
              destination.relativePath != "" else {
            throw HTTPFailure(status: 400, message: "A valid Destination header is required")
        }
        if fileManager.fileExists(atPath: destination.url.path) {
            guard request.header("overwrite")?.uppercased() == "T" else {
                throw HTTPFailure(status: 412, message: "Destination exists")
            }
            try fileManager.removeItem(at: destination.url)
        }
        try fileManager.createDirectory(at: destination.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if isCopy {
            try fileManager.copyItem(at: source.url, to: destination.url)
        } else {
            try fileManager.moveItem(at: source.url, to: destination.url)
        }
        try await respond(status: 201, body: Data(), over: connection)
    }

    private func readRequest(from connection: NWConnection) async throws -> (HTTPRequestHead, Data) {
        var buffer = Data()
        let delimiter = Data("\r\n\r\n".utf8)
        while buffer.range(of: delimiter) == nil {
            guard buffer.count <= 32_768 else {
                throw HTTPFailure(status: 431, message: "Request headers are too large")
            }
            buffer.append(try await readChunk(from: connection))
        }
        guard let range = buffer.range(of: delimiter),
              let head = HTTPRequestHead.parse(String(decoding: buffer.subdata(in: buffer.startIndex..<range.lowerBound), as: UTF8.self)) else {
            throw HTTPFailure(status: 400, message: "Malformed request")
        }
        return (head, buffer.subdata(in: range.upperBound..<buffer.endIndex))
    }

    private func readChunk(from connection: NWConnection) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, isComplete, error in
                if let error {
                    continuation.resume(throwing: error)
                } else if let data, !data.isEmpty {
                    continuation.resume(returning: data)
                } else if isComplete {
                    continuation.resume(returning: Data())
                } else {
                    continuation.resume(throwing: HTTPFailure(status: 400, message: "Incomplete request body"))
                }
            }
        }
    }

    private func respond(
        status: Int,
        headers: [String: String] = [:],
        body: Data,
        contentLength: Int? = nil,
        over connection: NWConnection
    ) async throws {
        try await send(HTTPResponseWriter.data(status: status, headers: headers, body: body, contentLength: contentLength), over: connection)
    }

    private func send(_ data: Data, over connection: NWConnection) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            })
        }
    }

    nonisolated static func bestLANHost() async -> String {
        TransferHubServer.currentLANIPv4Address() ?? "127.0.0.1"
    }

    private static func mimeType(for fileExtension: String) -> String {
        switch fileExtension.lowercased() {
        case "ipa", "dylib", "mobileprovision": "application/octet-stream"
        case "deb": "application/vnd.debian.binary-package"
        case "p12": "application/x-pkcs12"
        case "plist": "application/xml"
        default: "application/octet-stream"
        }
    }

    private static let emptyPropertyPatch = """
    <?xml version="1.0" encoding="utf-8"?>
    <d:multistatus xmlns:d="DAV:"><d:response><d:propstat><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response></d:multistatus>
    """

    static func portalHTML(files: [String]) -> String {
        let rows = files
            .filter { !$0.hasPrefix(".") }
            .map { fileName in
                let href = htmlEscape("/\(encodePathComponent(fileName))")
                return "<li><a href=\"\(href)\">\(htmlEscape(fileName))</a></li>"
            }
            .joined()
        return """
        <!doctype html><html lang="en"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1"><title>KagiStore WebDAV</title>
        <style>body{font-family:-apple-system,BlinkMacSystemFont,sans-serif;max-width:720px;margin:48px auto;padding:0 20px}
        ul{padding-left:18px}li{padding:6px 0}</style></head>
        <body><h1>WebDAV Mount</h1>
        <p>Mount this server in Finder (Go &gt; Connect to Server) or the Files app to move IPA, DEB, dylib, P12, and mobileprovision files.</p>
        <ul>\(rows.isEmpty ? "<li>No files yet.</li>" : rows)</ul></body></html>
        """
    }

    private static func encodePathComponent(_ value: String) -> String {
        value.utf8.map { byte in
            switch byte {
            case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0x2D, 0x2E, 0x5F, 0x7E:
                String(decoding: [byte], as: UTF8.self)
            default:
                String(format: "%%%02X", Int(byte))
            }
        }.joined()
    }

    private static func htmlEscape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }
}
