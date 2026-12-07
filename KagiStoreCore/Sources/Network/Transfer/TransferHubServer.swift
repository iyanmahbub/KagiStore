// Copyright (c) KagiStore. All rights reserved.

import Darwin
import Foundation
import KagiStoreDomain
import Storage
@preconcurrency import Network

/// Optional Basic Authentication credentials for browser uploads and WebDAV operations.
public struct TransferCredentials: Sendable, Equatable {
    public let username: String
    public let password: String

    public init(username: String, password: String) {
        self.username = username
        self.password = password
    }
}

/// LAN endpoint returned when the transfer listener becomes ready.
public struct TransferServerAddress: Sendable, Equatable {
    public let host: String
    public let port: UInt16

    public var url: URL? {
        var components = URLComponents()
        components.scheme = "http"
        components.host = host
        components.port = Int(port)
        components.path = "/"
        return components.url
    }
}

/// Thread-safe Wi-Fi upload portal and RFC 4918 WebDAV server.
public actor TransferHubServer: TransferServerProviding {
    public static let allowedExtensions: Set<String> = ["ipa", "deb", "dylib", "p12", "mobileprovision"]

    private let rootDirectory: URL
    private let fileManager: FileManager
    private let queue = DispatchQueue(label: "com.kagistore.transfer-hub")
    private let maximumHeaderBytes: Int
    private let maximumUploadBytes: Int64
    private var credentials: TransferCredentials?
    private var listener: NWListener?
    private var address: TransferServerAddress?
    private var startupContinuation: CheckedContinuation<UInt16, any Error>?

    public init(
        rootDirectory: URL,
        credentials: TransferCredentials? = nil,
        fileManager: FileManager = .default,
        maximumHeaderBytes: Int = 32_768,
        maximumUploadBytes: Int64 = 8_589_934_592
    ) {
        self.rootDirectory = rootDirectory.standardizedFileURL.resolvingSymlinksInPath()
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
        networkListener.newConnectionHandler = { [weak self] connection in
            Task { await self?.serve(connection) }
        }
        networkListener.stateUpdateHandler = { [weak self] state in
            Task { await self?.handleListenerState(state) }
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

    public func currentAddress() -> TransferServerAddress? {
        address
    }

    public func requiresAuthentication() -> Bool {
        credentials != nil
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

    private func serve(_ connection: NWConnection) async {
        connection.start(queue: queue)
        defer { connection.cancel() }

        do {
            let (head, initialBody) = try await readRequestHead(from: connection)
            let target = try guardResolve(head.target)
            guard TransferAuthentication.isAuthorized(head, credentials: credentials) else {
                try await sendResponse(
                    status: 401,
                    headers: ["WWW-Authenticate": "Basic realm=\"KagiStore Transfer\""],
                    body: Data("Authentication required".utf8),
                    over: connection
                )
                return
            }
            try await route(head, target: target, initialBody: initialBody, over: connection)
        } catch let error as HTTPFailure {
            try? await sendResponse(status: error.status, body: Data(error.message.utf8), over: connection)
        } catch {
            try? await sendResponse(status: 500, body: Data("Transfer failed".utf8), over: connection)
        }
    }

    private func route(
        _ request: HTTPRequestHead,
        target: TransferPathGuard.ResolvedTarget,
        initialBody: Data,
        over connection: NWConnection
    ) async throws {
        if request.method == "GET" {
            switch target.relativePath {
            case "api/certificate":
                try await serveCertificateSummary(over: connection)
                return
            case "api/certificate.cer":
                try await servePublicRootCertificate(over: connection)
                return
            case "api/files":
                try await serveRepositoryFileCatalog(over: connection)
                return
            default:
                break
            }
        }
        switch request.method {
        case "OPTIONS":
            try await sendResponse(status: 200, headers: [
                "Allow": "OPTIONS, GET, HEAD, PROPFIND, PUT, POST, DELETE, MKCOL, MOVE",
                "DAV": "1",
                "MS-Author-Via": "DAV"
            ], body: Data(), over: connection)
        case "PROPFIND":
            let depthHeader = request.header("depth") ?? "1"
            guard let depth = Int(depthHeader), depth == 0 || depth == 1 else {
                try await sendResponse(status: 400, body: Data("Unsupported PROPFIND depth".utf8), over: connection)
                return
            }
            let xml: String
            do {
                xml = try WebDAVResponseBuilder.propfindXML(rootDirectory: rootDirectory,
                                                            relativePath: target.relativePath,
                                                            depth: depth)
            } catch WebDAVResponseBuilder.ResponseError.missingResource {
                try await sendResponse(status: 404, body: Data("Not found".utf8), over: connection)
                return
            } catch {
                try await sendResponse(status: 400, body: Data("Invalid path".utf8), over: connection)
                return
            }
            try await sendResponse(
                status: 207,
                headers: ["Content-Type": "application/xml; charset=utf-8", "DAV": "1"],
                body: Data(xml.utf8),
                over: connection
            )
        case "GET", "HEAD":
            try await serveGET(target, headOnly: request.method == "HEAD", over: connection)
        case "PUT", "POST":
            try await receiveUpload(request, target: target, initialBody: initialBody, over: connection)
        case "DELETE":
            guard target.relativePath != "", fileManager.fileExists(atPath: target.url.path) else {
                try await sendResponse(status: 404, body: Data("Not found".utf8), over: connection)
                return
            }
            try fileManager.removeItem(at: target.url)
            try await sendResponse(status: 204, body: Data(), over: connection)
        case "MKCOL":
            guard !fileManager.fileExists(atPath: target.url.path) else {
                try await sendResponse(status: 405, body: Data("Resource already exists".utf8), over: connection)
                return
            }
            try fileManager.createDirectory(at: target.url, withIntermediateDirectories: true)
            try await sendResponse(status: 201, body: Data(), over: connection)
        case "MOVE":
            try await moveResource(request, source: target, over: connection)
        default:
            try await sendResponse(status: 405, body: Data("Unsupported method".utf8), over: connection)
        }
    }

    private func serveCertificateSummary(over connection: NWConnection) async throws {
        let summary = try LocalHTTPSCertificateAuthority.summary()
        var object: [String: Any] = [
            "subject": summary.subject,
            "sha256Fingerprint": summary.sha256Fingerprint
        ]
        if let expirationDate = summary.expirationDate {
            object["expiresAt"] = ISO8601DateFormatter().string(from: expirationDate)
        }
        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        try await sendResponse(
            status: 200,
            headers: ["Content-Type": "application/json; charset=utf-8", "Cache-Control": "no-store"],
            body: data,
            over: connection
        )
    }

    private func servePublicRootCertificate(over connection: NWConnection) async throws {
        let certificate = try LocalHTTPSCertificateAuthority.rootCertificateData()
        try await sendResponse(
            status: 200,
            headers: [
                "Content-Type": "application/pkix-cert",
                "Content-Disposition": "attachment; filename=\"KagiStore-Local-HTTPS-Root.cer\"",
                "Cache-Control": "no-store"
            ],
            body: certificate,
            over: connection
        )
    }

    private func serveRepositoryFileCatalog(over connection: NWConnection) async throws {
        let data = try Self.repositoryFileCatalog(
            rootDirectory: rootDirectory,
            fileManager: fileManager,
            authenticationRequired: credentials != nil
        )
        try await sendResponse(
            status: 200,
            headers: ["Content-Type": "application/json; charset=utf-8", "Cache-Control": "no-store"],
            body: data,
            over: connection
        )
    }

    /// Returns a JSON catalog of regular, top-level IPA files without following symlinks.
    nonisolated static func repositoryFileCatalog(
        rootDirectory: URL,
        fileManager: FileManager = .default,
        authenticationRequired: Bool = false
    ) throws -> Data {
        let root = rootDirectory.standardizedFileURL.resolvingSymlinksInPath()
        guard fileManager.fileExists(atPath: root.path) else {
            return try JSONSerialization.data(
                withJSONObject: ["files": [], "authenticationRequired": authenticationRequired],
                options: [.sortedKeys]
            )
        }
        let urls = try fileManager.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        )
        let safePathCharacters = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        let rootPrefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        let files: [[String: Any]] = urls.compactMap { url in
            guard url.pathExtension.lowercased() == "ipa",
                  let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
                  values.isRegularFile == true,
                  values.isSymbolicLink != true else {
                return nil
            }
            let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
            guard resolved.path != root.path,
                  resolved.path.hasPrefix(rootPrefix),
                  let encodedName = url.lastPathComponent.addingPercentEncoding(withAllowedCharacters: safePathCharacters) else {
                return nil
            }
            return [
                "name": url.lastPathComponent,
                "path": "/\(encodedName)",
                "size": values.fileSize ?? 0
            ]
        }.sorted { ($0["name"] as? String ?? "") < ($1["name"] as? String ?? "") }
        return try JSONSerialization.data(
            withJSONObject: ["files": files, "authenticationRequired": authenticationRequired],
            options: [.sortedKeys]
        )
    }

    private func readRequestHead(from connection: NWConnection) async throws -> (HTTPRequestHead, Data) {
        var buffer = Data()
        let delimiter = Data("\r\n\r\n".utf8)
        var range = buffer.range(of: delimiter)
        while range == nil {
            guard buffer.count <= maximumHeaderBytes else {
                throw HTTPFailure(status: 431, message: "Request headers are too large")
            }
            buffer.append(try await receiveChunk(from: connection))
            range = buffer.range(of: delimiter)
        }
        guard let headerRange = range else { throw HTTPFailure(status: 400, message: "Malformed request") }
        guard headerRange.lowerBound <= maximumHeaderBytes else {
            throw HTTPFailure(status: 431, message: "Request headers are too large")
        }
        let headerData = buffer.subdata(in: buffer.startIndex..<headerRange.lowerBound)
        let bodyStart = headerRange.upperBound
        let initialBody = buffer.subdata(in: bodyStart..<buffer.endIndex)
        guard let headerText = String(data: headerData, encoding: .utf8),
              let request = HTTPRequestHead.parse(headerText) else {
            throw HTTPFailure(status: 400, message: "Malformed request")
        }
        return (request, initialBody)
    }

    private func receiveUpload(
        _ request: HTTPRequestHead,
        target: TransferPathGuard.ResolvedTarget,
        initialBody: Data,
        over connection: NWConnection
    ) async throws {
        let fileName: String
        if let queryName = uploadFileName(from: request.target) {
            fileName = URL(fileURLWithPath: queryName).lastPathComponent
        } else if let last = target.components.last {
            fileName = last
        } else {
            throw HTTPFailure(status: 400, message: "A file name is required")
        }
        guard Self.allowedExtensions.contains(URL(fileURLWithPath: fileName).pathExtension.lowercased()) else {
            throw HTTPFailure(status: 415, message: "Unsupported file type")
        }
        guard let rawLength = request.header("content-length"),
            let contentLength = Int64(rawLength),
            contentLength > 0 else {
            throw HTTPFailure(status: 411, message: "A positive Content-Length is required")
        }
        guard contentLength <= maximumUploadBytes else {
            throw HTTPFailure(status: 413, message: "Upload exceeds the configured size limit")
        }
        let destinationDirectory = target.relativePath.isEmpty ? rootDirectory : target.url.deletingLastPathComponent()
        try fileManager.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
        let destination = destinationDirectory.appendingPathComponent(fileName)
        guard !fileManager.fileExists(atPath: destination.path) else {
            throw HTTPFailure(status: 409, message: "A file with that name already exists")
        }
        let temporaryURL = rootDirectory.appendingPathComponent(".upload-\(UUID().uuidString)")
        guard fileManager.createFile(atPath: temporaryURL.path, contents: nil) else {
            throw HTTPFailure(status: 500, message: "Could not create an upload file")
        }

        do {
            let handle = try FileHandle(forWritingTo: temporaryURL)
            defer { try? handle.close() }
            var written = Int64(0)
            if !initialBody.isEmpty {
                let bytes = Data(initialBody.prefix(Int(min(Int64(initialBody.count), contentLength))))
                try handle.write(contentsOf: bytes)
                written += Int64(bytes.count)
            }
            while written < contentLength {
                let chunk = try await receiveChunk(from: connection)
                let remaining = contentLength - written
                let bytes = chunk.count > remaining ? Data(chunk.prefix(Int(remaining))) : chunk
                try handle.write(contentsOf: bytes)
                written += Int64(bytes.count)
            }
            try handle.close()
            try fileManager.moveItem(at: temporaryURL, to: destination)
        } catch {
            try? fileManager.removeItem(at: temporaryURL)
            throw error
        }
        try await sendResponse(status: 201, body: Data("Imported \(fileName)".utf8), over: connection)
    }

    private func serveGET(_ target: TransferPathGuard.ResolvedTarget,
                          headOnly: Bool,
                          over connection: NWConnection) async throws {
        if target.relativePath.isEmpty {
            let body = Data(Self.uploadPortal(accept: Self.allowedExtensions.sorted()).utf8)
            try await sendResponse(
                status: 200,
                headers: ["Content-Type": "text/html; charset=utf-8"],
                body: headOnly ? Data() : body,
                contentLength: body.count,
                over: connection
            )
            return
        }
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: target.url.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            try await sendResponse(status: 404, body: Data("Not found".utf8), over: connection)
            return
        }
        let attributes = try fileManager.attributesOfItem(atPath: target.url.path)
        let size = (attributes[.size] as? NSNumber)?.intValue ?? 0
        let mimeType = Self.mimeType(for: target.url.pathExtension)
        try await sendHeaders(
            status: 200,
            headers: ["Content-Type": mimeType],
            contentLength: size,
            over: connection
        )
        guard !headOnly else { return }
        let handle = try FileHandle(forReadingFrom: target.url)
        defer { try? handle.close() }
        while let chunk = try handle.read(upToCount: 64 * 1024), !chunk.isEmpty {
            try await sendData(chunk, over: connection)
        }
    }

    private func moveResource(
        _ request: HTTPRequestHead,
        source: TransferPathGuard.ResolvedTarget,
        over connection: NWConnection
    ) async throws {
        guard source.relativePath != "",
              fileManager.fileExists(atPath: source.url.path),
              let destinationHeader = request.header("destination"),
              let destinationTarget = try? guardResolve(destinationHeader) else {
            throw HTTPFailure(status: 400, message: "A valid Destination header is required")
        }
        guard destinationTarget.relativePath != "",
              destinationTarget.url != source.url else {
            throw HTTPFailure(status: 403, message: "Invalid MOVE destination")
        }
        if fileManager.fileExists(atPath: destinationTarget.url.path) {
            guard request.header("overwrite")?.uppercased() == "T" else {
                throw HTTPFailure(status: 412, message: "Destination already exists")
            }
            try fileManager.removeItem(at: destinationTarget.url)
        }
        try fileManager.createDirectory(at: destinationTarget.url.deletingLastPathComponent(),
                                                                                            withIntermediateDirectories: true)
        try fileManager.moveItem(at: source.url, to: destinationTarget.url)
        try await sendResponse(status: 201, body: Data(), over: connection)
    }

    private func guardResolve(_ target: String) throws -> TransferPathGuard.ResolvedTarget {
        try TransferPathGuard(root: rootDirectory).resolve(target)
    }

    private func uploadFileName(from target: String) -> String? {
        guard let components = URLComponents(string: target) else { return nil }
        return components.queryItems?.first(where: { $0.name == "filename" })?.value
    }

    private static func mimeType(for fileExtension: String) -> String {
        switch fileExtension.lowercased() {
        case "ipa": "application/octet-stream"
        case "deb": "application/vnd.debian.binary-package"
        case "dylib": "application/octet-stream"
        case "p12": "application/x-pkcs12"
        case "mobileprovision": "application/octet-stream"
        default: "application/octet-stream"
        }
    }

    public nonisolated static func currentLANIPv4Address() -> String? {
        lanIPv4Address()
    }

    nonisolated static func isPrivateLANIPv4(_ address: String) -> Bool {
        let octets = address.split(separator: ".").compactMap { Int($0) }
        guard octets.count == 4, octets.allSatisfy({ (0...255).contains($0) }) else { return false }
        let first = octets[0]
        let second = octets[1]
        return first == 10
            || (first == 172 && (16...31).contains(second))
            || (first == 192 && second == 168)
            || (first == 100 && (64...127).contains(second))
    }

    nonisolated static func lanIPv4Address() -> String? {
        var firstAddress: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&firstAddress) == 0 else { return nil }
        defer { freeifaddrs(firstAddress) }
        var currentAddress = firstAddress
        while let entry = currentAddress {
            let interface = entry.pointee
            let flags = UInt32(interface.ifa_flags)
            let interfaceIsActive = flags & UInt32(IFF_UP) != 0
                && flags & UInt32(IFF_RUNNING) != 0
                && flags & UInt32(IFF_LOOPBACK) == 0
            if let address = interface.ifa_addr,
               Int32(address.pointee.sa_family) == AF_INET,
               interfaceIsActive,
               interface.ifa_name.map({ String(cString: $0).hasPrefix("en") }) == true {
                var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                let result = buffer.withUnsafeMutableBufferPointer { pointer in
                    guard let baseAddress = pointer.baseAddress else { return EAI_FAIL }
                    return getnameinfo(
                        address,
                        socklen_t(MemoryLayout<sockaddr_in>.size),
                        baseAddress,
                        socklen_t(pointer.count),
                        nil,
                        0,
                        NI_NUMERICHOST
                    )
                }
                if result == 0 {
                    let host = String(cString: buffer)
                    if Self.isPrivateLANIPv4(host) {
                        return host
                    }
                }
            }
            currentAddress = interface.ifa_next
        }
        return nil
    }

    static func uploadPortal(accept: [String]) -> String {
        UploadPortalPage.render(accept: accept)
    }
}
