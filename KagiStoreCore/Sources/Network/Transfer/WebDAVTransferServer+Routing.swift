// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreDomain
import Network

extension WebDAVTransferServer {
    static func isPublicPortalRequest(
        _ request: HTTPRequestHead,
        relativePath: String,
        enabled: Bool
    ) -> Bool {
        enabled && request.method == "GET" && relativePath.isEmpty
    }

    func serve(_ connection: NWConnection) async {
        connection.start(queue: queue)
        defer { connection.cancel() }
        do {
            let (request, body) = try await readRequest(from: connection)
            let target = try TransferPathGuard(root: rootDirectory).resolve(request.target)
            let isPublicPortal = Self.isPublicPortalRequest(
                request,
                relativePath: target.relativePath,
                enabled: configuration.allowBrowserPortal
            )
            if !isPublicPortal
                && !TransferAuthentication.isAuthorized(request, credentials: configuration.credentials) {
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
            try await sendOptions(over: connection)
        case "PROPFIND":
            try await sendProperties(request, target: target, over: connection)
        case "PROPPATCH":
            try await acknowledgePropertyPatch(over: connection)
        case "GET", "HEAD":
            try await sendFile(target, headOnly: request.method == "HEAD", over: connection)
        case "PUT":
            try await storeUpload(request, target: target, initialBody: body, over: connection)
        case "DELETE":
            try await deleteResource(target, over: connection)
        case "MKCOL":
            try await createCollection(target, over: connection)
        case "MOVE", "COPY":
            try await copyOrMove(request, source: target, isCopy: request.method == "COPY", over: connection)
        default:
            try await respond(status: 405, body: Data("Unsupported method".utf8), over: connection)
        }
    }

    private func sendOptions(over connection: NWConnection) async throws {
        try await respond(status: 200, headers: [
            "DAV": Self.davCapabilities,
            "MS-Author-Via": "DAV",
            "Allow": "OPTIONS, GET, HEAD, PROPFIND, PROPPATCH, PUT, DELETE, MKCOL, COPY, MOVE"
        ], body: Data(), over: connection)
    }

    private func sendProperties(
        _ request: HTTPRequestHead,
        target: TransferPathGuard.ResolvedTarget,
        over connection: NWConnection
    ) async throws {
        let depth = Int(request.header("depth") ?? "1") ?? 1
        guard depth == 0 || depth == 1 else {
            try await respond(status: 403, body: Data("Only depth 0 and 1 are supported".utf8), over: connection)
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
            try await respond(status: 404, body: Data("Not found".utf8), over: connection)
            return
        }
        try await respond(
            status: 207,
            headers: ["Content-Type": "application/xml; charset=utf-8", "DAV": Self.davCapabilities],
            body: Data(xml.utf8),
            over: connection
        )
    }

    private func acknowledgePropertyPatch(over connection: NWConnection) async throws {
        // Metadata is not persisted; acknowledging keeps Finder mount probing quiet.
        try await respond(
            status: 207,
            headers: ["Content-Type": "application/xml; charset=utf-8"],
            body: Data(Self.emptyPropertyPatch.utf8),
            over: connection
        )
    }

    private func deleteResource(
        _ target: TransferPathGuard.ResolvedTarget,
        over connection: NWConnection
    ) async throws {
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
    }

    private func createCollection(
        _ target: TransferPathGuard.ResolvedTarget,
        over connection: NWConnection
    ) async throws {
        guard !fileManager.fileExists(atPath: target.url.path) else {
            try await respond(status: 405, body: Data("Collection exists".utf8), over: connection)
            return
        }
        try fileManager.createDirectory(at: target.url, withIntermediateDirectories: true)
        try await respond(status: 201, body: Data(), over: connection)
    }

    func sendFile(
        _ target: TransferPathGuard.ResolvedTarget,
        headOnly: Bool,
        over connection: NWConnection
    ) async throws {
        if target.relativePath.isEmpty {
            guard configuration.allowBrowserPortal else {
                try await respond(status: 404, body: Data("Not found".utf8), over: connection)
                return
            }
            let files = (try? fileManager.contentsOfDirectory(atPath: rootDirectory.path)) ?? []
            let html = Data(WebDAVPortal.render(files: files).utf8)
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
        let response = HTTPResponseWriter.data(
            status: 200,
            headers: headers,
            body: Data(),
            contentLength: size
        )
        try await send(response, over: connection)
        let handle = try FileHandle(forReadingFrom: target.url)
        defer { try? handle.close() }
        while let chunk = try handle.read(upToCount: 128 * 1024), !chunk.isEmpty {
            try await send(chunk, over: connection)
        }
    }

    func copyOrMove(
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
        try fileManager.createDirectory(
            at: destination.url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        if isCopy {
            try fileManager.copyItem(at: source.url, to: destination.url)
        } else {
            try fileManager.moveItem(at: source.url, to: destination.url)
        }
        try await respond(status: 201, body: Data(), over: connection)
    }
}
