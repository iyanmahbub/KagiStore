// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreDomain
import Network
import Storage

extension TransferHubServer {
    func serve(_ connection: NWConnection) async {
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
        if try await routeMetadataGET(request, target: target, over: connection) { return }
        try await routeRequestMethod(request, target: target, initialBody: initialBody, over: connection)
    }

    private func routeRequestMethod(
        _ request: HTTPRequestHead,
        target: TransferPathGuard.ResolvedTarget,
        initialBody: Data,
        over connection: NWConnection
    ) async throws {
        switch request.method {
        case "OPTIONS":
            try await sendOptionsResponse(over: connection)
        case "PROPFIND":
            try await sendPropfindResponse(request, target: target, over: connection)
        case "GET", "HEAD":
            try await serveGET(target, headOnly: request.method == "HEAD", over: connection)
        case "PUT", "POST":
            try await receiveUpload(request, target: target, initialBody: initialBody, over: connection)
        case "DELETE":
            try await deleteResource(target, over: connection)
        case "MKCOL":
            try await createCollection(target, over: connection)
        case "MOVE":
            try await moveResource(request, source: target, over: connection)
        default:
            try await sendResponse(status: 405, body: Data("Unsupported method".utf8), over: connection)
        }
    }

    private func routeMetadataGET(
        _ request: HTTPRequestHead,
        target: TransferPathGuard.ResolvedTarget,
        over connection: NWConnection
    ) async throws -> Bool {
        guard request.method == "GET" else { return false }
        switch target.relativePath {
        case "api/certificate":
            try await serveCertificateSummary(over: connection)
        case "api/certificate.cer":
            try await servePublicRootCertificate(over: connection)
        case "api/files":
            try await serveRepositoryFileCatalog(over: connection)
        default:
            return false
        }
        return true
    }

    private func sendOptionsResponse(over connection: NWConnection) async throws {
        try await sendResponse(status: 200, headers: [
            "Allow": "OPTIONS, GET, HEAD, PROPFIND, PUT, POST, DELETE, MKCOL, MOVE",
            "DAV": "1",
            "MS-Author-Via": "DAV"
        ], body: Data(), over: connection)
    }

    private func sendPropfindResponse(
        _ request: HTTPRequestHead,
        target: TransferPathGuard.ResolvedTarget,
        over connection: NWConnection
    ) async throws {
        let depthHeader = request.header("depth") ?? "1"
        guard let depth = Int(depthHeader), depth == 0 || depth == 1 else {
            try await sendResponse(status: 400, body: Data("Unsupported PROPFIND depth".utf8), over: connection)
            return
        }
        let xml: String
        do {
            xml = try WebDAVResponseBuilder.propfindXML(
                rootDirectory: rootDirectory,
                relativePath: target.relativePath,
                depth: depth
            )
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
    }

    private func deleteResource(
        _ target: TransferPathGuard.ResolvedTarget,
        over connection: NWConnection
    ) async throws {
        guard target.relativePath != "", fileManager.fileExists(atPath: target.url.path) else {
            try await sendResponse(status: 404, body: Data("Not found".utf8), over: connection)
            return
        }
        try fileManager.removeItem(at: target.url)
        try await sendResponse(status: 204, body: Data(), over: connection)
    }

    private func createCollection(
        _ target: TransferPathGuard.ResolvedTarget,
        over connection: NWConnection
    ) async throws {
        guard !fileManager.fileExists(atPath: target.url.path) else {
            try await sendResponse(status: 405, body: Data("Resource already exists".utf8), over: connection)
            return
        }
        try fileManager.createDirectory(at: target.url, withIntermediateDirectories: true)
        try await sendResponse(status: 201, body: Data(), over: connection)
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
        let safePathCharacters = CharacterSet(
            charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
        )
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
                  let encodedName = url.lastPathComponent.addingPercentEncoding(
                      withAllowedCharacters: safePathCharacters
                  ) else {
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
}
