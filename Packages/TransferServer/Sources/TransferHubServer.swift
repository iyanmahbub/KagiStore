// Copyright (c) KagiStore. All rights reserved.

import CoreDomain
import Darwin
import Foundation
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
    private var startupContinuation: CheckedContinuation<UInt16, Error>?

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
        startupContinuation?.resume(throwing: KagiError.unavailable("The transfer server stopped before becoming ready."))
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
        default:
            break
        }
    }

    private func serve(_ connection: NWConnection) async {
        connection.start(queue: queue)
        defer { connection.cancel() }

        do {
            let (head, initialBody) = try await readRequestHead(from: connection)
            let target = try safeTarget(head.target)
            let isPortalEntry = head.method == "GET" && target.relativePath.isEmpty
            guard isPortalEntry || isAuthorized(head) else {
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
        target: SafeTarget,
        initialBody: Data,
        over connection: NWConnection
    ) async throws {
        switch request.method {
        case "OPTIONS":
            try await sendResponse(status: 200, headers: [
                "Allow": "OPTIONS, GET, HEAD, PROPFIND, PUT, POST, DELETE, MKCOL, MOVE",
                "DAV": "1",
                "MS-Author-Via": "DAV"
            ], body: Data(), over: connection)
        case "PROPFIND":
            let depthHeader = request.headers["depth"] ?? "1"
            guard let depth = Int(depthHeader), depth == 0 || depth == 1 else {
                try await sendResponse(status: 400, body: Data("Unsupported PROPFIND depth".utf8), over: connection)
                return
            }
            let xml: String
            do {
                xml = try WebDAVResponseBuilder.propfindXML(
                    rootDirectory: rootDirectory,
                    relativePath: target.relativePath,
                    depth: depth,
                    fileManager: fileManager
                )
            } catch WebDAVResponseBuilder.ResponseError.missingResource {
                try await sendResponse(status: 404, body: Data("Not found".utf8), over: connection)
                return
            } catch WebDAVResponseBuilder.ResponseError.invalidPath {
                try await sendResponse(status: 403, body: Data("Invalid path".utf8), over: connection)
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
            guard target.url != rootDirectory else {
                try await sendResponse(status: 403, body: Data("The import root cannot be removed".utf8), over: connection)
                return
            }
            guard fileManager.fileExists(atPath: target.url.path) else {
                try await sendResponse(status: 404, body: Data("Not found".utf8), over: connection)
                return
            }
            try fileManager.removeItem(at: target.url)
            try await sendResponse(status: 204, body: Data(), over: connection)
        case "MKCOL":
            guard target.url != rootDirectory else {
                try await sendResponse(status: 405, body: Data("Collection already exists".utf8), over: connection)
                return
            }
            guard !fileManager.fileExists(atPath: target.url.path) else {
                try await sendResponse(status: 405, body: Data("Collection already exists".utf8), over: connection)
                return
            }
            try fileManager.createDirectory(at: target.url, withIntermediateDirectories: false)
            try await sendResponse(status: 201, body: Data(), over: connection)
        case "MOVE":
            try await moveResource(request, source: target, over: connection)
        default:
            try await sendResponse(
                status: 405,
                headers: ["Allow": "OPTIONS, GET, HEAD, PROPFIND, PUT, POST, DELETE, MKCOL, MOVE"],
                body: Data("Method not allowed".utf8),
                over: connection
            )
        }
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
        target: SafeTarget,
        initialBody: Data,
        over connection: NWConnection
    ) async throws {
        let fileName: String
        if target.relativePath == "upload", let queryName = target.query["filename"] {
            fileName = URL(fileURLWithPath: queryName).lastPathComponent
        } else if let last = target.pathComponents.last {
            fileName = last
        } else {
            throw HTTPFailure(status: 400, message: "A file name is required")
        }
        guard Self.allowedExtensions.contains(URL(fileURLWithPath: fileName).pathExtension.lowercased()) else {
            throw HTTPFailure(status: 415, message: "Unsupported file type")
        }
        guard let rawLength = request.headers["content-length"], let contentLength = Int64(rawLength), contentLength > 0 else {
            throw HTTPFailure(status: 411, message: "A positive Content-Length is required")
        }
        guard contentLength <= maximumUploadBytes else {
            throw HTTPFailure(status: 413, message: "Upload exceeds the configured size limit")
        }
        let destinationDirectory = target.relativePath == "upload" ? rootDirectory : target.url.deletingLastPathComponent()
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

    private func serveGET(_ target: SafeTarget, headOnly: Bool, over connection: NWConnection) async throws {
        if target.relativePath.isEmpty {
            let body = Data(Self.uploadPortal.utf8)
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

    private func moveResource(_ request: HTTPRequestHead, source: SafeTarget, over connection: NWConnection) async throws {
        guard source.url != rootDirectory,
              fileManager.fileExists(atPath: source.url.path),
              let destinationHeader = request.headers["destination"],
              let destinationTarget = try safeTarget(destinationHeader) else {
            throw HTTPFailure(status: 400, message: "A valid Destination header is required")
        }
        guard destinationTarget.url != rootDirectory,
              destinationTarget.url != source.url else {
            throw HTTPFailure(status: 403, message: "Invalid MOVE destination")
        }
        if fileManager.fileExists(atPath: destinationTarget.url.path) {
            guard request.headers["overwrite"]?.uppercased() == "T" else {
                throw HTTPFailure(status: 412, message: "Destination already exists")
            }
            try fileManager.removeItem(at: destinationTarget.url)
        }
        try fileManager.createDirectory(at: destinationTarget.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fileManager.moveItem(at: source.url, to: destinationTarget.url)
        try await sendResponse(status: 201, body: Data(), over: connection)
    }

    private func safeTarget(_ target: String) throws -> SafeTarget {
        let absolute: URL
        if let url = URL(string: target), url.scheme != nil {
            guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  components.host == address?.host || components.host == "localhost" || components.host == "127.0.0.1" else {
                throw HTTPFailure(status: 400, message: "The request targets a different host")
            }
            absolute = URL(fileURLWithPath: components.path)
        } else {
            guard let components = URLComponents(string: target) else {
                throw HTTPFailure(status: 400, message: "Invalid request path")
            }
            let decodedPath = components.percentEncodedPath.removingPercentEncoding ?? components.path
            absolute = URL(fileURLWithPath: decodedPath)
        }
        let decodedPath = absolute.path
        guard !decodedPath.contains("\\"), !decodedPath.contains("\0") else {
            throw HTTPFailure(status: 400, message: "Invalid request path")
        }
        let pathParts = decodedPath.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard !pathParts.contains(where: { $0 == "." || $0 == ".." }) else {
            throw HTTPFailure(status: 403, message: "Path traversal is not allowed")
        }
        let resolved = pathParts.reduce(rootDirectory) { directory, component in
            directory.appendingPathComponent(component, isDirectory: false)
        }.standardizedFileURL.resolvingSymlinksInPath()
        guard resolved.path == rootDirectory.path || resolved.path.hasPrefix(rootDirectory.path + "/") else {
            throw HTTPFailure(status: 403, message: "Path is outside the import directory")
        }
        var query: [String: String] = [:]
        if let components = URLComponents(string: target) {
            for item in components.queryItems ?? [] where query[item.name] == nil {
                query[item.name] = item.value
            }
        }
        return SafeTarget(url: resolved, relativePath: pathParts.joined(separator: "/"), pathComponents: pathParts, query: query)
    }

    private func isAuthorized(_ request: HTTPRequestHead) -> Bool {
        guard let credentials else { return true }
        guard let authorization = request.headers["authorization"] else { return false }
        let authorizationFields = authorization.split(separator: " ", maxSplits: 1)
        guard authorizationFields.count == 2,
              String(authorizationFields[0]).caseInsensitiveCompare("Basic") == .orderedSame,
              let decoded = Data(base64Encoded: String(authorizationFields[1])),
              let supplied = String(data: decoded, encoding: .utf8) else { return false }
        let expected = "\(credentials.username):\(credentials.password)"
        return constantTimeEqual(Data(supplied.utf8), Data(expected.utf8))
    }

    private func receiveChunk(from connection: NWConnection) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, isComplete, error in
                if let error {
                    continuation.resume(throwing: error)
                } else if let data, !data.isEmpty {
                    continuation.resume(returning: data)
                } else if isComplete {
                    continuation.resume(throwing: HTTPFailure(status: 400, message: "The client closed the request early"))
                } else {
                    continuation.resume(throwing: HTTPFailure(status: 400, message: "The client sent an empty request chunk"))
                }
            }
        }
    }

    private func sendResponse(
        status: Int,
        headers: [String: String] = [:],
        body: Data,
        contentLength: Int? = nil,
        over connection: NWConnection
    ) async throws {
        try await sendHeaders(status: status, headers: headers, contentLength: contentLength ?? body.count, over: connection)
        if !body.isEmpty { try await sendData(body, over: connection) }
    }

    private func sendHeaders(status: Int, headers: [String: String], contentLength: Int, over connection: NWConnection) async throws {
        let reason = Self.reasonPhrase(status)
        var lines = ["HTTP/1.1 \(status) \(reason)", "Content-Length: \(contentLength)", "Connection: close"]
        for (name, value) in headers {
            lines.append("\(name): \(value)")
        }
        lines.append("\r\n")
        try await sendData(Data(lines.joined(separator: "\r\n").utf8), over: connection)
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

    private func constantTimeEqual(_ lhs: Data, _ rhs: Data) -> Bool {
        var difference = UInt8(lhs.count == rhs.count ? 0 : 1)
        let count = max(lhs.count, rhs.count)
        for index in 0..<count {
            let left = index < lhs.count ? lhs[index] : 0
            let right = index < rhs.count ? rhs[index] : 0
            difference |= left ^ right
        }
        return difference == 0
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

    private static func reasonPhrase(_ status: Int) -> String {
        switch status {
        case 200: "OK"
        case 201: "Created"
        case 204: "No Content"
        case 207: "Multi-Status"
        case 400: "Bad Request"
        case 401: "Unauthorized"
        case 403: "Forbidden"
        case 404: "Not Found"
        case 405: "Method Not Allowed"
        case 411: "Length Required"
        case 412: "Precondition Failed"
        case 413: "Payload Too Large"
        case 415: "Unsupported Media Type"
        case 431: "Request Header Fields Too Large"
        default: "Internal Server Error"
        }
    }

    public nonisolated static func currentLANIPv4Address() -> String? {
        lanIPv4Address()
    }

    private nonisolated static func isPrivateLANIPv4(_ address: String) -> Bool {
        let octets = address.split(separator: ".").compactMap { Int($0) }
        guard octets.count == 4, octets.allSatisfy({ (0...255).contains($0) }) else { return false }
        let first = octets[0]
        let second = octets[1]
        return first == 10
            || (first == 172 && (16...31).contains(second))
            || (first == 192 && second == 168)
            || (first == 100 && (64...127).contains(second))
    }

    private nonisolated static func lanIPv4Address() -> String? {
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

    private static let uploadPortal = """
    <!doctype html>
    <html lang="en">
    <head>
      <meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
      <title>Transfer files</title>
      <style>
        :root{color-scheme:light dark;font-family:-apple-system,BlinkMacSystemFont,"SF Pro Text",sans-serif;background:#f5f5f7;color:#1d1d1f}
        @media(prefers-color-scheme:dark){:root{background:#1c1c1e;color:#f5f5f7}}
        body{max-width:760px;margin:0 auto;padding:40px 20px;line-height:1.45}
        h1{font-size:32px;letter-spacing:-.04em;margin:0 0 8px}p{color:#6e6e73}
        .drop{border:1px dashed #86868b;border-radius:18px;padding:48px 20px;text-align:center;background:rgba(128,128,128,.06);transition:border-color .15s,background .15s}
        .drop.active{border-color:#007aff;background:rgba(0,122,255,.08)}button{border:0;border-radius:980px;background:#007aff;color:#fff;padding:11px 20px;font:inherit;font-weight:600;cursor:pointer}
        .credentials{display:grid;grid-template-columns:repeat(auto-fit,minmax(180px,1fr));gap:12px;margin:20px 0}.credentials label{display:grid;gap:5px;color:#6e6e73;font-size:13px}
        .credentials input{width:100%;padding:10px;border:1px solid rgba(128,128,128,.4);border-radius:9px;background:transparent;color:inherit;font:inherit}
        #files{position:absolute;width:1px;height:1px;opacity:0}ul{padding:0;list-style:none}li{padding:10px 0;border-bottom:1px solid rgba(128,128,128,.25)}
      </style>
    </head>
    <body>
      <main><h1>Transfer files</h1><p>Choose a file or drop it here. Supported formats: IPA, DEB, dylib, P12 and mobileprovision.</p>
        <div class="credentials">
          <label>Username<input id="username" type="text" autocomplete="username"></label>
          <label>Password<input id="password" type="password" autocomplete="current-password"></label>
        </div>
        <p>Credentials are used only for this page session. Basic Authentication is not encrypted over HTTP.</p>
        <section class="drop" id="drop"><p>Drop files to upload</p><button id="choose" type="button">Choose files</button><input id="files" type="file" multiple accept=".ipa,.deb,.dylib,.p12,.mobileprovision"></section>
        <ul id="status" aria-live="polite"></ul>
      </main>
      <script>
        const drop=document.getElementById('drop');
        const input=document.getElementById('files');
        const status=document.getElementById('status');
        const username=document.getElementById('username');
        const password=document.getElementById('password');
        document.getElementById('choose').addEventListener('click',()=>input.click());
        for(const event of ['dragenter','dragover'])drop.addEventListener(event,e=>{e.preventDefault();drop.classList.add('active')});
        for(const event of ['dragleave','drop'])drop.addEventListener(event,e=>{e.preventDefault();drop.classList.remove('active')});
        drop.addEventListener('drop',e=>upload(e.dataTransfer.files));
        input.addEventListener('change',()=>upload(input.files));
        function authorizationHeaders(){
          if(!username.value&&!password.value)return {};
          const bytes=new TextEncoder().encode(username.value+':'+password.value);
          const binary=Array.from(bytes,byte=>String.fromCharCode(byte)).join('');
          return {Authorization:'Basic '+btoa(binary)};
        }
        function upload(files){
          for(const file of files){
            const row=document.createElement('li');
            row.textContent='Uploading '+file.name;
            status.prepend(row);
            fetch('/upload?filename='+encodeURIComponent(file.name),{method:'PUT',headers:authorizationHeaders(),body:file})
              .then(response=>{row.textContent=response.ok?'Imported '+file.name:'Could not upload '+file.name+' ('+response.status+')'})
              .catch(()=>{row.textContent='Could not upload '+file.name});
          }
        }
      </script>
    </body>
    </html>
    """
}

private struct SafeTarget {
    let url: URL
    let relativePath: String
    let pathComponents: [String]
    let query: [String: String]
}

private struct HTTPRequestHead {
    let method: String
    let target: String
    let headers: [String: String]

    static func parse(_ source: String) -> HTTPRequestHead? {
        let lines = source.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let fields = requestLine.split(separator: " ")
        guard fields.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let separator = line.firstIndex(of: ":") else { continue }
            let name = line[..<separator].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: separator)...].trimmingCharacters(in: .whitespaces)
            headers[name] = value
        }
        return HTTPRequestHead(method: String(fields[0]).uppercased(), target: String(fields[1]), headers: headers)
    }
}

private struct HTTPFailure: Error {
    let status: Int
    let message: String
}
