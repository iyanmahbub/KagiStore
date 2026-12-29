//
//  InstallServer.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Darwin
import Foundation
import Network
import Security

/// Loopback server that hands a signed package to the system installer.
///
/// Over-the-air installs fetch the manifest and package over HTTPS; with
/// no public host involved, this listener serves both from the device
/// itself. A per-install token gates every request, the TLS listener
/// presents the certificate `LocalInstallCA` issues, and a plain sibling
/// listener keeps loopback diagnostics possible without the trust step.
public final class InstallServer: @unchecked Sendable {
    /// TLS port the system installer is pointed at.
    public static let tlsPort: UInt16 = 47616
    /// Plain port for local diagnostics only.
    public static let plainPort: UInt16 = 47617

    public enum ServerError: Error, Equatable {
        case tlsUnavailable
    }

    /// What the server is offering during one install.
    public struct ServedPackage: Sendable {
        public let packageURL: URL
        public let manifestData: Data
        public let token: String

        public init(
            packageURL: URL, manifestData: Data,
            token: String = ServedPackage.newToken()
        ) {
            self.packageURL = packageURL
            self.manifestData = manifestData
            self.token = token
        }

        /// An unguessable token for a single install.
        public static func newToken() -> String {
            UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        }
    }

    /// One recorded request, newest last.
    public struct Event: Equatable, Sendable {
        public let date: Date
        public let path: String
        public let status: Int
    }

    private let queue = DispatchQueue(label: "com.kagistore.install-server")
    private var tlsListener: NWListener?
    private var plainListener: NWListener?
    private var connections: [NWConnection] = []
    private var package: ServedPackage?
    private var packagesByToken: [String: ServedPackage] = [:]
    private var packageTokenOrder: [String] = []
    private let maximumRetainedPackages = 8
    private var eventLog: [Event] = []

    public init() {}

    public var isRunning: Bool {
        queue.sync { tlsListener != nil || plainListener != nil }
    }

    public var servedPackage: ServedPackage? {
        queue.sync { package }
    }

    /// Recent request log, for the diagnostics export.
    public var recentEvents: [Event] {
        Array(queue.sync { eventLog.suffix(50) })
    }

    /// The manifest URL to hand to `itms-services` for a token.
    public static func manifestURL(token: String) -> URL? {
        URL(string: "https://127.0.0.1:\(tlsPort)/manifest.plist?token=\(token)")
    }

    /// The package URL the manifest should name for a token.
    public static func packageURL(token: String) -> URL? {
        URL(string: "https://127.0.0.1:\(tlsPort)/app.ipa?token=\(token)")
    }

    /// Starts both listeners. Safe to call again; a running server is
    /// left as-is so an install in flight is not disturbed.
    public func start(identity: SecIdentity) throws {
        try queue.sync {
            if tlsListener != nil { return }
            guard let secIdentity = sec_identity_create(identity) else {
                throw ServerError.tlsUnavailable
            }
            let tlsOptions = NWProtocolTLS.Options()
            sec_protocol_options_set_local_identity(
                tlsOptions.securityProtocolOptions, secIdentity)
            tlsListener = try makeListener(port: Self.tlsPort, tls: tlsOptions)
            plainListener = try? makeListener(port: Self.plainPort, tls: nil)
        }
    }

    /// Publishes the package for the next install requests.
    public func serve(_ served: ServedPackage) {
        queue.sync {
            if packagesByToken[served.token] == nil {
                packageTokenOrder.append(served.token)
            }
            packagesByToken[served.token] = served
            package = served
            while packageTokenOrder.count > maximumRetainedPackages {
                let expiredToken = packageTokenOrder.removeFirst()
                packagesByToken.removeValue(forKey: expiredToken)
            }
        }
    }

    /// Stops serving and closes every connection.
    public func stop() {
        queue.sync { stopLocked() }
    }

    private func stopLocked() {
        tlsListener?.cancel()
        tlsListener = nil
        plainListener?.cancel()
        plainListener = nil
        connections.forEach { $0.cancel() }
        connections.removeAll()
        package = nil
        packagesByToken.removeAll()
        packageTokenOrder.removeAll()
    }

    private func makeListener(
        port: UInt16,
        tls: NWProtocolTLS.Options?
    ) throws -> NWListener {
        let parameters = NWParameters.tcp
        if let tls {
            parameters.defaultProtocolStack.applicationProtocols.insert(
                tls,
                at: 0)
        }
        guard let nwPort = NWEndpoint.Port(rawValue: port),
            let listener = try? NWListener(using: parameters, on: nwPort)
        else {
            throw ServerError.tlsUnavailable
        }
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        listener.stateUpdateHandler = { [weak self] state in
            if case .failed(let error) = state {
                self?.record(path: "listener:\(port)", status: 0)
                self?.logLine("listener on \(port) failed: \(error)")
            }
        }
        listener.start(queue: queue)
        return listener
    }

    private func accept(_ connection: NWConnection) {
        connections.append(connection)
        connection.start(queue: queue)
        receive(connection, buffer: Data())
    }

    private func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(
            minimumIncompleteLength: 1,
            maximumLength: 32 * 1024
        ) { [weak self] data, _, complete, error in
            guard let self else { return }
            self.queue.async {
                var buffer = buffer
                if let data { buffer.append(data) }
                if let range = buffer.range(of: Data("\r\n\r\n".utf8)) {
                    let head = Data(buffer[..<range.lowerBound])
                    self.handle(connection, request: head)
                } else if complete || error != nil || buffer.count > 16_384 {
                    self.respond(
                        connection, path: "-", status: 400,
                        body: Data("Bad Request".utf8),
                        contentType: "text/plain")
                } else {
                    self.receive(connection, buffer: buffer)
                }
            }
        }
    }

    /// The response the server owes for a request target: the whole
    /// token and routing decision, without a live connection, so the
    /// rules that guard the loopback can be tested on their own.
    public struct RoutedResponse: Equatable, Sendable {
        /// Path without the query, as recorded in the event log.
        public let path: String
        public let status: Int
        public let body: Data
        public let contentType: String
    }

    /// Routes a request target against the package currently served.
    /// The token is checked first: without it — or with the wrong one
    /// — nothing, not even the manifest, is revealed.
    public static func route(
        target: String,
        served: ServedPackage?
    ) -> RoutedResponse {
        let path = requestPath(target)
        guard isAuthorized(target: target, served: served), let served else {
            return RoutedResponse(
                path: path, status: 403,
                body: Data("Forbidden".utf8),
                contentType: "text/plain")
        }
        switch path {
        case "/manifest.plist":
            return RoutedResponse(
                path: path, status: 200,
                body: served.manifestData,
                contentType: "application/x-plist")
        case "/app.ipa":
            // Loopback only: one package read per request keeps the
            // implementation small at the cost of a transient buffer.
            guard let body = try? Data(contentsOf: served.packageURL) else {
                return RoutedResponse(
                    path: path, status: 500,
                    body: Data("Package Unavailable".utf8),
                    contentType: "text/plain")
            }
            return RoutedResponse(
                path: path, status: 200, body: body,
                contentType: "application/octet-stream")
        default:
            return RoutedResponse(
                path: path, status: 404,
                body: Data("Not Found".utf8),
                contentType: "text/plain")
        }
    }

    private static func requestPath(_ target: String) -> String {
        String(target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
    }

    private static func requestToken(_ target: String) -> String? {
        let segments = target.split(
            separator: "?", maxSplits: 1,
            omittingEmptySubsequences: false)
        guard segments.count == 2 else { return nil }
        var tokens: [String] = []
        for item in segments[1].split(
            separator: "&",
            omittingEmptySubsequences: false)
        {
            let pair = item.split(
                separator: "=", maxSplits: 1,
                omittingEmptySubsequences: false)
            guard pair.first == "token" else { continue }
            guard pair.count == 2, !pair[1].isEmpty else { return nil }
            tokens.append(String(pair[1]))
        }
        return tokens.count == 1 ? tokens[0] : nil
    }

    static func selectServedPackage(
        target: String, from packages: [String: ServedPackage]
    ) -> ServedPackage? {
        guard let token = requestToken(target) else { return nil }
        return packages[token]
    }

    private static func isAuthorized(
        target: String,
        served: ServedPackage?
    ) -> Bool {
        guard let served else { return false }
        return requestToken(target) == served.token
    }

    private func packageForRequest(_ target: String) -> ServedPackage? {
        Self.selectServedPackage(target: target, from: packagesByToken)
    }

    private func handle(_ connection: NWConnection, request: Data) {
        guard let text = String(data: request, encoding: .utf8),
            let firstLine = text.components(separatedBy: "\r\n").first
        else {
            respond(
                connection, path: "-", status: 400,
                body: Data("Bad Request".utf8), contentType: "text/plain")
            return
        }
        let parts = firstLine.split(separator: " ")
        guard parts.count >= 2 else {
            respond(
                connection, path: "-", status: 400,
                body: Data("Bad Request".utf8), contentType: "text/plain")
            return
        }
        let method = String(parts[0])
        guard method == "GET" || method == "HEAD" else {
            respond(
                connection, path: "-", status: 405,
                body: Data("Method Not Allowed".utf8),
                contentType: "text/plain")
            return
        }
        let target = String(parts[1])
        let rangeHeader = text.components(separatedBy: "\r\n").dropFirst()
            .compactMap { line -> String? in
                guard let colon = line.firstIndex(of: ":"),
                    line[..<colon].trimmingCharacters(in: .whitespaces)
                        .caseInsensitiveCompare("Range") == .orderedSame
                else { return nil }
                return String(line[line.index(after: colon)...])
                    .trimmingCharacters(in: .whitespaces)
            }.first
        let path = Self.requestPath(target)
        let served = packageForRequest(target)
        if path == "/app.ipa" {
            guard let served else {
                respond(
                    connection, path: path, status: 403,
                    body: Data("Forbidden".utf8),
                    contentType: "text/plain")
                return
            }
            servePackage(
                connection, path: path, package: served,
                rangeHeader: rangeHeader, headOnly: method == "HEAD")
            return
        }
        let routed = Self.route(target: target, served: served)
        respond(
            connection, path: routed.path, status: routed.status,
            body: method == "HEAD" ? Data() : routed.body,
            contentType: routed.contentType,
            contentLength: Int64(routed.body.count))
    }

    private func servePackage(
        _ connection: NWConnection, path: String,
        package: ServedPackage, rangeHeader: String?,
        headOnly: Bool
    ) {
        do {
            let handle = try openRegularPackage(at: package.packageURL)
            let size = try packageSize(of: handle)
            let resolution = HTTPByteRange.resolve(rangeHeader, fileSize: size)
            switch resolution {
            case .unsatisfiable:
                try? handle.close()
                respond(
                    connection, path: path, status: 416, body: Data(),
                    contentType: "application/octet-stream", contentLength: 0,
                    additionalHeaders: ["Content-Range: bytes */\(size)"])
            case .full(let length):
                if headOnly {
                    try? handle.close()
                    respond(
                        connection, path: path, status: 200, body: Data(),
                        contentType: "application/octet-stream",
                        contentLength: length)
                } else {
                    streamPackage(
                        connection, path: path, handle: handle,
                        offset: 0, length: length, status: 200,
                        contentRange: nil)
                }
            case .partial(let range):
                let length = range.upperBound - range.lowerBound + 1
                let header = "bytes \(range.lowerBound)-\(range.upperBound)/\(size)"
                if headOnly {
                    try? handle.close()
                    respond(
                        connection, path: path, status: 206, body: Data(),
                        contentType: "application/octet-stream",
                        contentLength: length,
                        additionalHeaders: ["Content-Range: \(header)"])
                } else {
                    streamPackage(
                        connection, path: path, handle: handle,
                        offset: range.lowerBound, length: length,
                        status: 206, contentRange: header)
                }
            }
        } catch {
            respond(
                connection, path: path, status: 500,
                body: Data("Package Unavailable".utf8),
                contentType: "text/plain")
        }
    }

    private enum FileServerError: Error {
        case invalidPackage
    }

    /// Opens one regular package file without following a symbolic link,
    /// then keeps that descriptor for the complete response stream.
    private func openRegularPackage(at url: URL) throws -> FileHandle {
        guard url.isFileURL else { throw FileServerError.invalidPackage }
        let descriptor = url.path.withCString {
            Darwin.open($0, O_RDONLY | O_NOFOLLOW)
        }
        guard descriptor >= 0 else { throw FileServerError.invalidPackage }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard Darwin.fstat(descriptor, &info) == 0,
            (info.st_mode & S_IFMT) == S_IFREG,
            info.st_size >= 0
        else {
            try? handle.close()
            throw FileServerError.invalidPackage
        }
        return handle
    }

    private func packageSize(of handle: FileHandle) throws -> Int64 {
        var info = stat()
        guard Darwin.fstat(handle.fileDescriptor, &info) == 0,
            (info.st_mode & S_IFMT) == S_IFREG,
            info.st_size >= 0
        else {
            throw FileServerError.invalidPackage
        }
        return Int64(info.st_size)
    }

    private func streamPackage(
        _ connection: NWConnection, path: String,
        handle: FileHandle, offset: Int64, length: Int64,
        status: Int, contentRange: String?
    ) {
        do {
            try handle.seek(toOffset: UInt64(offset))
            let headers = contentRange.map { ["Content-Range: \($0)"] } ?? []
            let head = responseHead(
                status: status,
                contentType: "application/octet-stream",
                contentLength: length,
                additionalHeaders: headers)
            record(path: path, status: status)
            connection.send(
                content: Data(head.utf8),
                completion: .contentProcessed { [weak self] error in
                    guard let self else { try? handle.close(); connection.cancel(); return }
                    guard error == nil else { try? handle.close(); connection.cancel(); return }
                    self.sendFileChunks(connection, handle: handle, remaining: length)
                })
        } catch {
            respond(
                connection, path: path, status: 500,
                body: Data("Package Unavailable".utf8),
                contentType: "text/plain")
        }
    }

    private func sendFileChunks(
        _ connection: NWConnection,
        handle: FileHandle, remaining: Int64
    ) {
        guard remaining > 0 else {
            try? handle.close()
            connection.cancel()
            return
        }
        do {
            let count = Int(min(Int64(64 * 1_024), remaining))
            guard let chunk = try handle.read(upToCount: count), !chunk.isEmpty,
                Int64(chunk.count) <= remaining
            else {
                try? handle.close()
                connection.cancel()
                return
            }
            let left = remaining - Int64(chunk.count)
            connection.send(
                content: chunk,
                completion: .contentProcessed { [weak self] error in
                    guard let self, error == nil else {
                        try? handle.close()
                        connection.cancel()
                        return
                    }
                    self.sendFileChunks(connection, handle: handle, remaining: left)
                })
        } catch {
            try? handle.close()
            connection.cancel()
        }
    }

    private func respond(
        _ connection: NWConnection, path: String,
        status: Int, body: Data, contentType: String,
        contentLength: Int64? = nil,
        additionalHeaders: [String] = []
    ) {
        record(path: path, status: status)
        let head = responseHead(
            status: status, contentType: contentType,
            contentLength: contentLength ?? Int64(body.count),
            additionalHeaders: additionalHeaders)
        var message = Data(head.utf8)
        message.append(body)
        connection.send(
            content: message,
            completion: .contentProcessed { _ in connection.cancel() })
    }

    private func responseHead(
        status: Int, contentType: String,
        contentLength: Int64,
        additionalHeaders: [String] = []
    ) -> String {
        let reason: String
        switch status {
        case 200: reason = "OK"
        case 206: reason = "Partial Content"
        case 400: reason = "Bad Request"
        case 403: reason = "Forbidden"
        case 404: reason = "Not Found"
        case 405: reason = "Method Not Allowed"
        case 416: reason = "Range Not Satisfiable"
        default: reason = "Error"
        }
        return "HTTP/1.1 \(status) \(reason)\r\n"
            + "Content-Type: \(contentType)\r\n"
            + "Accept-Ranges: bytes\r\n"
            + "Content-Length: \(contentLength)\r\n"
            + additionalHeaders.map { $0 + "\r\n" }.joined()
            + "Connection: close\r\n\r\n"
    }

    private func record(path: String, status: Int) {
        queue.async {
            self.eventLog.append(Event(date: Date(), path: path, status: status))
            if self.eventLog.count > 200 {
                self.eventLog.removeFirst(self.eventLog.count - 200)
            }
        }
    }

    private func logLine(_ message: String) {
        StoreLog.shared.info("install-server", message)
    }
}
