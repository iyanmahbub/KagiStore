// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import Network

extension TransferHubServer {
    func readRequestHead(from connection: NWConnection) async throws -> (HTTPRequestHead, Data) {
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

    func receiveUpload(
        _ request: HTTPRequestHead,
        target: TransferPathGuard.ResolvedTarget,
        initialBody: Data,
        over connection: NWConnection
    ) async throws {
        let uploadTarget = try resolvedUploadTarget(request, target: target)
        guard let fileName = uploadTarget.components.last else {
            throw HTTPFailure(status: 400, message: "A file name is required")
        }
        try validateUploadTarget(uploadTarget)
        let contentLength = try uploadContentLength(request)
        guard contentLength <= maximumUploadBytes else {
            throw HTTPFailure(status: 413, message: "Upload exceeds the configured size limit")
        }
        let (destination, temporaryURL) = try prepareUpload(at: uploadTarget)
        try await writeUpload(
            initialBody,
            contentLength: contentLength,
            temporaryURL: temporaryURL,
            destination: destination,
            over: connection
        )
        try await sendResponse(status: 201, body: Data("Imported \(fileName)".utf8), over: connection)
    }

    private func resolvedUploadTarget(
        _ request: HTTPRequestHead,
        target: TransferPathGuard.ResolvedTarget
    ) throws -> TransferPathGuard.ResolvedTarget {
        guard let queryName = uploadFileName(from: request.target) else {
            guard target.components.last != nil else {
                throw HTTPFailure(status: 400, message: "A file name is required")
            }
            return target
        }
        guard !queryName.isEmpty,
              !queryName.hasPrefix("/"),
              !queryName.hasPrefix("\\"),
              !queryName.contains("\\"),
              !queryName.contains("\0") else {
            throw HTTPFailure(status: 400, message: "Invalid upload path")
        }
        var components = URLComponents()
        components.scheme = "http"
        components.host = "localhost"
        components.path = "/" + queryName
        guard let encodedTarget = components.url?.absoluteString else {
            throw HTTPFailure(status: 400, message: "Invalid upload path")
        }
        let resolved = try TransferPathGuard(root: rootDirectory).resolve(encodedTarget)
        guard resolved.components.last != nil else {
            throw HTTPFailure(status: 400, message: "A file name is required")
        }
        return resolved
    }

    private func validateUploadTarget(_ target: TransferPathGuard.ResolvedTarget) throws {
        guard let fileName = target.components.last,
              !fileName.hasPrefix("."),
              target.components.allSatisfy({ !$0.hasPrefix(".") }),
              selectedDestination.allowsUpload(relativePath: target.relativePath) else {
            throw HTTPFailure(status: 415, message: "Unsupported file type or upload destination")
        }
    }

    private func uploadContentLength(_ request: HTTPRequestHead) throws -> Int64 {
        guard let rawLength = request.header("content-length"),
              let contentLength = Int64(rawLength),
              contentLength > 0 else {
            throw HTTPFailure(status: 411, message: "A positive Content-Length is required")
        }
        return contentLength
    }

    private func prepareUpload(
        at target: TransferPathGuard.ResolvedTarget
    ) throws -> (destination: URL, temporaryURL: URL) {
        let directory = target.url.deletingLastPathComponent()
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = target.url
        guard !fileManager.fileExists(atPath: destination.path) else {
            throw HTTPFailure(status: 409, message: "A file with that name already exists")
        }
        let temporaryURL = rootDirectory.appendingPathComponent(".upload-\(UUID().uuidString)")
        guard fileManager.createFile(atPath: temporaryURL.path, contents: nil) else {
            throw HTTPFailure(status: 500, message: "Could not create an upload file")
        }
        return (destination, temporaryURL)
    }

    private func writeUpload(
        _ initialBody: Data,
        contentLength: Int64,
        temporaryURL: URL,
        destination: URL,
        over connection: NWConnection
    ) async throws {
        do {
            let handle = try FileHandle(forWritingTo: temporaryURL)
            defer { try? handle.close() }
            var written = Int64(0)
            if !initialBody.isEmpty {
                let bytes = Data(initialBody.prefix(Int(min(Int64(initialBody.count), contentLength))))
                try handle.write(contentsOf: bytes)
                written += Int64(bytes.count)
            }
            written = try await writeRemainingUpload(
                to: handle,
                written: written,
                total: contentLength,
                over: connection
            )
            try handle.close()
            try fileManager.moveItem(at: temporaryURL, to: destination)
        } catch {
            try? fileManager.removeItem(at: temporaryURL)
            throw error
        }
    }

    private func writeRemainingUpload(
        to handle: FileHandle,
        written: Int64,
        total: Int64,
        over connection: NWConnection
    ) async throws -> Int64 {
        var totalWritten = written
        while totalWritten < total {
            let chunk = try await receiveChunk(from: connection)
            let remaining = total - totalWritten
            let bytes = chunk.count > remaining ? Data(chunk.prefix(Int(remaining))) : chunk
            try handle.write(contentsOf: bytes)
            totalWritten += Int64(bytes.count)
        }
        return totalWritten
    }

    func serveGET(
        _ target: TransferPathGuard.ResolvedTarget,
        headOnly: Bool,
        over connection: NWConnection
    ) async throws {
        if target.relativePath.isEmpty {
            let body = Data(Self.uploadPortal(accept: selectedDestination.allowedExtensions.sorted()).utf8)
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

    func moveResource(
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
        try fileManager.createDirectory(
            at: destinationTarget.url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try fileManager.moveItem(at: source.url, to: destinationTarget.url)
        try await sendResponse(status: 201, body: Data(), over: connection)
    }

    func guardResolve(_ target: String) throws -> TransferPathGuard.ResolvedTarget {
        try TransferPathGuard(root: rootDirectory).resolve(target)
    }

    private func uploadFileName(from target: String) -> String? {
        guard let components = URLComponents(string: target) else { return nil }
        return components.queryItems?.first(where: { $0.name == "filename" })?.value
    }

    private static func mimeType(for fileExtension: String) -> String {
        switch fileExtension.lowercased() {
        case "ipa", "dylib", "framework", "bundle", "appex", "kgbackup", "kagibackup":
            "application/octet-stream"
        case "deb": "application/vnd.debian.binary-package"
        case "p12": "application/x-pkcs12"
        case "mobileprovision": "application/octet-stream"
        default: "application/octet-stream"
        }
    }
}
