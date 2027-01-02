//
//  LocalFileTransferRuntime.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import Foundation
import Network

/// A bounded single-request HTTP/WebDAV server for the app-owned workspace.
/// The caller must explicitly start it and supply a credential policy.
/// Connections are closed after each request; request bodies are never streamed
/// directly into a destination file.
public final class LocalFileTransferRuntime: @unchecked Sendable {
    public enum RuntimeError: Error, LocalizedError, Equatable {
        case alreadyRunning
        case invalidRoot
        case invalidPort
        case listenerFailed(String)

        public var errorDescription: String? {
            switch self {
            case .alreadyRunning: "The Web Manager is already running."
            case .invalidRoot: "The shared folder is not a safe app-owned directory."
            case .invalidPort: "The selected port is invalid."
            case .listenerFailed(let reason): "The Web Manager could not start: \(reason)"
            }
        }
    }

    public let policy: LocalFileTransferServer
    public let rootDirectory: URL
    private let queue = DispatchQueue(label: "app.kagistore.web-manager", qos: .userInitiated)
    private let lock = NSLock()
    private var listener: NWListener?
    private var running = false
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private let maximumConcurrentConnections = 8
    private let maximumHeaderBytes = 32 * 1_024
    private let maximumRequestBytes = 128 * 1_024 * 1_024
    private let maximumDownloadBytes = 128 * 1_024 * 1_024

    public init(rootDirectory: URL, policy: LocalFileTransferServer) throws {
        guard rootDirectory.isFileURL,
            let values = try? rootDirectory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
            values.isDirectory == true, values.isSymbolicLink != true
        else { throw RuntimeError.invalidRoot }
        guard policy.port > 0, NWEndpoint.Port(rawValue: policy.port) != nil else {
            throw RuntimeError.invalidPort
        }
        self.rootDirectory = rootDirectory.standardizedFileURL.resolvingSymlinksInPath()
        self.policy = policy
    }

    public var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return running
    }

    public func start() throws {
        lock.lock()
        defer { lock.unlock() }
        guard !running else { throw RuntimeError.alreadyRunning }
        guard let port = NWEndpoint.Port(rawValue: policy.port) else {
            throw RuntimeError.invalidPort
        }
        do {
            let created = try NWListener(using: .tcp, on: port)
            created.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                if case .failed = state { self.stop() }
            }
            created.newConnectionHandler = { [weak self] connection in
                guard let self else { connection.cancel(); return }
                self.accept(connection)
            }
            listener = created
            running = true
            created.start(queue: queue)
        } catch {
            throw RuntimeError.listenerFailed(error.localizedDescription)
        }
    }

    public func stop() {
        lock.lock()
        let active = listener
        let activeConnections = Array(connections.values)
        listener = nil
        connections.removeAll()
        running = false
        lock.unlock()
        active?.cancel()
        activeConnections.forEach { $0.cancel() }
    }

    private func accept(_ connection: NWConnection) {
        let identifier = ObjectIdentifier(connection)
        lock.lock()
        guard running, connections.count < maximumConcurrentConnections else {
            lock.unlock()
            connection.cancel()
            return
        }
        connections[identifier] = connection
        lock.unlock()
        connection.stateUpdateHandler = { [weak self] state in
            if case .cancelled = state {
                self?.release(connection, identifier: identifier)
            }
        }
        connection.start(queue: queue)
        receive(connection, buffer: Data())
    }

    private func release(_ connection: NWConnection, identifier: ObjectIdentifier) {
        lock.lock()
        connections.removeValue(forKey: identifier)
        lock.unlock()
    }

    private func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1_024) {
            [weak self] data, _, complete, error in
            guard let self else { connection.cancel(); return }
            var next = buffer
            if let data { next.append(data) }
            if next.count > self.maximumRequestBytes + self.maximumHeaderBytes {
                self.send(connection, status: 413, body: Data("Request too large".utf8))
                return
            }
            do {
                if let request = try self.parseIfComplete(next) {
                    let response = try self.respond(request)
                    self.send(connection, status: response.status, headers: response.headers, body: response.body)
                    return
                }
                if complete || error != nil {
                    self.send(connection, status: 400, body: Data("Incomplete request".utf8))
                    return
                }
                self.receive(connection, buffer: next)
            } catch {
                let refusal = error as? LocalFileTransferServer.Refusal
                let headers =
                    refusal.map { refusal -> [String: String] in
                        if case .methodNotAllowed(let allowed) = refusal {
                            return ["Allow": allowed.joined(separator: ", ")]
                        }
                        return [:]
                    } ?? [:]
                self.send(
                    connection, status: refusal?.statusCode ?? 500,
                    headers: headers, body: Data(error.localizedDescription.utf8))
            }
        }
    }

    private struct ParsedRequest {
        let method: String
        let path: String
        let authorization: String?
        let contentLength: Int
        let body: Data
        let depth: String
    }

    private func parseIfComplete(_ data: Data) throws -> ParsedRequest? {
        guard let marker = data.range(of: Data("\r\n\r\n".utf8)) else {
            if data.count > maximumHeaderBytes {
                throw LocalFileTransferServer.Refusal.tooLarge(limit: maximumHeaderBytes)
            }
            return nil
        }
        guard marker.lowerBound <= maximumHeaderBytes,
            let headerText = String(data: data[..<marker.lowerBound], encoding: .utf8)
        else { throw LocalFileTransferServer.Refusal.rejected(status: 400, detail: "Malformed HTTP headers.") }
        let lines = headerText.components(separatedBy: "\r\n")
        guard let first = lines.first else {
            throw LocalFileTransferServer.Refusal.rejected(status: 400, detail: "Missing request line.")
        }
        let requestLine = first.split(separator: " ", omittingEmptySubsequences: true)
        guard requestLine.count == 3, requestLine[2].hasPrefix("HTTP/1.") else {
            throw LocalFileTransferServer.Refusal.rejected(status: 400, detail: "Malformed request line.")
        }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else {
                throw LocalFileTransferServer.Refusal.rejected(status: 400, detail: "Malformed HTTP header.")
            }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty, headers[key] == nil else {
                throw LocalFileTransferServer.Refusal.rejected(status: 400, detail: "Duplicate or empty HTTP header.")
            }
            headers[key] = value
        }
        guard headers["host"] != nil else {
            throw LocalFileTransferServer.Refusal.rejected(status: 400, detail: "The Host header is required.")
        }
        guard headers["transfer-encoding"] == nil else {
            throw LocalFileTransferServer.Refusal.rejected(status: 501, detail: "Chunked request bodies are not supported.")
        }
        let method = String(requestLine[0]).uppercased()
        if (method == "PUT" || method == "POST") && headers["content-length"] == nil {
            throw LocalFileTransferServer.Refusal.rejected(status: 411, detail: "Content-Length is required.")
        }
        let length = Int(headers["content-length"] ?? "0") ?? -1
        guard length >= 0, length <= min(policy.maximumUploadBytes, maximumRequestBytes) else {
            throw LocalFileTransferServer.Refusal.tooLarge(limit: min(policy.maximumUploadBytes, maximumRequestBytes))
        }
        let bodyStart = marker.upperBound
        guard data.count >= bodyStart + length else { return nil }
        let target = String(requestLine[1])
        let path = String(target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)[0])
        return ParsedRequest(
            method: method,
            path: path,
            authorization: headers["authorization"],
            contentLength: length,
            body: Data(data[bodyStart..<(bodyStart + length)]),
            depth: headers["depth"] ?? "0")
    }

    private struct Response {
        let status: Int
        let headers: [String: String]
        let body: Data
    }

    private func respond(_ request: ParsedRequest) throws -> Response {
        let decision = policy.route(
            .init(
                method: request.method, path: request.path,
                authorizationHeader: request.authorization,
                contentLength: request.contentLength))
        guard case .serve(let route, let relativePath) = decision else {
            if case .refuse(let refusal) = decision { throw refusal }
            throw LocalFileTransferServer.Refusal.rejected(status: 400, detail: "Invalid route.")
        }

        if route == .dropPage {
            return Response(status: 200, headers: ["Content-Type": "text/html; charset=utf-8"], body: Data(Self.dropPage.utf8))
        }
        let target = try safeURL(relativePath, allowMissingLeaf: route == .davPut || route == .davMkcol)
        switch route {
        case .dropPage:
            throw LocalFileTransferServer.Refusal.rejected(status: 400, detail: "Invalid route.")
        case .davOptions:
            return Response(
                status: 200,
                headers: [
                    "Allow": LocalFileTransferServer.webDAVAllowHeader,
                    "DAV": "1",
                    "MS-Author-Via": "DAV",
                ], body: Data())
        case .upload, .davPut:
            guard !FileManager.default.fileExists(atPath: target.path) else {
                throw LocalFileTransferServer.Refusal.rejected(status: 409, detail: "The destination already exists.")
            }
            guard FileManager.default.fileExists(atPath: target.deletingLastPathComponent().path) else {
                throw LocalFileTransferServer.Refusal.rejected(status: 409, detail: "The destination folder does not exist.")
            }
            let temporary = target.deletingLastPathComponent()
                .appendingPathComponent(".kagi-upload-\(UUID().uuidString)")
            do {
                try request.body.write(to: temporary, options: [.atomic])
                try FileManager.default.moveItem(at: temporary, to: target)
            } catch {
                try? FileManager.default.removeItem(at: temporary)
                throw LocalFileTransferServer.Refusal.rejected(status: 500, detail: "The upload could not be committed safely.")
            }
            return Response(status: 201, headers: ["Location": "/" + relativePath], body: Data("Uploaded".utf8))
        case .davGet:
            let values = try target.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true,
                let size = values.fileSize, size <= maximumDownloadBytes
            else { throw LocalFileTransferServer.Refusal.rejected(status: 404, detail: "File not found or too large.") }
            let body = try Data(contentsOf: target, options: [.mappedIfSafe])
            return Response(
                status: 200,
                headers: [
                    "Content-Type": "application/octet-stream",
                    "Content-Disposition": "attachment; filename=\"\(target.lastPathComponent)\"",
                ], body: body)
        case .davDelete:
            guard target != rootDirectory else {
                throw LocalFileTransferServer.Refusal.rejected(status: 403, detail: "The workspace root cannot be deleted.")
            }
            try FileManager.default.removeItem(at: target)
            return Response(status: 204, headers: [:], body: Data())
        case .davMkcol:
            guard !FileManager.default.fileExists(atPath: target.path) else {
                throw LocalFileTransferServer.Refusal.rejected(status: 405, detail: "The collection already exists.")
            }
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
            return Response(status: 201, headers: [:], body: Data())
        case .davPropfind:
            let values = try target.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard values.isSymbolicLink != true else {
                throw LocalFileTransferServer.Refusal.rejected(status: 403, detail: "Symbolic links are not exposed.")
            }
            var entries: [(URL, URLResourceValues)] = [(target, values)]
            if values.isDirectory == true && request.depth != "0" {
                guard request.depth == "1" else {
                    throw LocalFileTransferServer.Refusal.rejected(status: 403, detail: "Only Depth 0 or 1 is supported.")
                }
                let children = try FileManager.default.contentsOfDirectory(
                    at: target, includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey],
                    options: [.skipsHiddenFiles])
                guard children.count <= 512 else {
                    throw LocalFileTransferServer.Refusal.tooLarge(limit: 512)
                }
                for child in children {
                    let childValues = try child.resourceValues(forKeys: [
                        .isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
                    ])
                    if childValues.isSymbolicLink != true { entries.append((child, childValues)) }
                }
            }
            let xml = Self.propfindXML(entries, root: rootDirectory)
            return Response(status: 207, headers: ["Content-Type": "application/xml; charset=utf-8"], body: Data(xml.utf8))
        }
    }

    private func safeURL(_ relativePath: String, allowMissingLeaf: Bool) throws -> URL {
        var candidate = rootDirectory
        let pieces = relativePath.split(separator: "/").map(String.init)
        guard !pieces.isEmpty else {
            if allowMissingLeaf { throw LocalFileTransferServer.Refusal.rejected(status: 409, detail: "A file name is required.") }
            return rootDirectory
        }
        for (index, piece) in pieces.enumerated() {
            guard piece != ".", piece != "..", !piece.isEmpty, !piece.contains("\\"),
                !piece.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
            else { throw LocalFileTransferServer.Refusal.pathOutsideWorkspace(relativePath) }
            candidate.appendPathComponent(piece)
            if FileManager.default.fileExists(atPath: candidate.path) {
                let values = try candidate.resourceValues(forKeys: [.isSymbolicLinkKey])
                guard values.isSymbolicLink != true else {
                    throw LocalFileTransferServer.Refusal.pathOutsideWorkspace(relativePath)
                }
            } else if index != pieces.count - 1 {
                throw LocalFileTransferServer.Refusal.rejected(status: 404, detail: "Parent folder not found.")
            }
        }
        let parent = candidate.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath()
        guard parent.path == rootDirectory.path || parent.path.hasPrefix(rootDirectory.path + "/") else {
            throw LocalFileTransferServer.Refusal.pathOutsideWorkspace(relativePath)
        }
        if !allowMissingLeaf && !FileManager.default.fileExists(atPath: candidate.path) {
            throw LocalFileTransferServer.Refusal.rejected(status: 404, detail: "File not found.")
        }
        return candidate
    }

    private func send(
        _ connection: NWConnection, status: Int,
        headers: [String: String] = [:], body: Data
    ) {
        let reason: String
        switch status {
        case 200: reason = "OK"
        case 201: reason = "Created"
        case 204: reason = "No Content"
        case 207: reason = "Multi-Status"
        case 400: reason = "Bad Request"
        case 401: reason = "Unauthorized"
        case 403: reason = "Forbidden"
        case 404: reason = "Not Found"
        case 405: reason = "Method Not Allowed"
        case 409: reason = "Conflict"
        case 411: reason = "Length Required"
        case 413: reason = "Payload Too Large"
        case 500: reason = "Internal Server Error"
        case 501: reason = "Not Implemented"
        default: reason = "Error"
        }
        var response = "HTTP/1.1 \(status) \(reason)\r\n"
        response += "Content-Length: \(body.count)\r\n"
        response += "Connection: close\r\n"
        response += "X-Content-Type-Options: nosniff\r\n"
        response += "Cache-Control: no-store\r\n"
        if status == 401 {
            response += "WWW-Authenticate: Basic realm=\"KagiStore\", charset=\"UTF-8\"\r\n"
        }
        for (key, value) in headers { response += "\(key): \(value)\r\n" }
        response += "\r\n"
        var bytes = Data(response.utf8)
        bytes.append(body)
        connection.send(content: bytes, completion: .contentProcessed { _ in connection.cancel() })
    }

    private static func propfindXML(_ entries: [(URL, URLResourceValues)], root: URL) -> String {
        func escape(_ value: String) -> String {
            value.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
                .replacingOccurrences(of: "\"", with: "&quot;")
                .replacingOccurrences(of: "'", with: "&apos;")
        }
        let responses = entries.map { url, values -> String in
            let path =
                url.standardizedFileURL.path == root.path ? "/" : "/" + String(url.standardizedFileURL.path.dropFirst(root.path.count + 1))
            let href = path.split(separator: "/").map { escape(String($0)) }.joined(separator: "/")
            let resourceType = values.isDirectory == true ? "<d:collection/>" : ""
            let length = values.fileSize ?? 0
            return
                "<d:response><d:href>\(href)</d:href><d:propstat><d:prop><d:resourcetype>\(resourceType)</d:resourcetype><d:getcontentlength>\(length)</d:getcontentlength></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>"
        }.joined()
        return "<?xml version=\"1.0\" encoding=\"utf-8\"?><d:multistatus xmlns:d=\"DAV:\">\(responses)</d:multistatus>"
    }

    private static let dropPage = """
        <!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1"><title>KagiStore Web Manager</title></head>
        <body style="font:16px -apple-system,system-ui;margin:2rem;max-width:42rem"><h1>KagiStore</h1><p>Upload an IPA or other file into the shared workspace.</p>
        <label>Username <input id="user" value="kagi" autocomplete="username"></label><br><label>Password <input id="pass" type="password" autocomplete="current-password"></label><br>
        <input id="file" type="file"><button id="send">Upload</button><p id="status"></p>
        <script>document.getElementById('send').onclick=async()=>{const f=document.getElementById('file').files[0];if(!f)return;const s=document.getElementById('status');const u=document.getElementById('user').value;const p=document.getElementById('pass').value;s.textContent='Uploading…';try{const auth='Basic '+btoa(unescape(encodeURIComponent(u+':'+p)));const r=await fetch('/'+encodeURIComponent(f.name),{method:'PUT',headers:{Authorization:auth},body:f});s.textContent=r.ok?'Uploaded. Return to KagiStore to import it.':'Upload failed: '+r.status}catch(e){s.textContent='Upload failed: '+e}}</script></body></html>
        """
}
