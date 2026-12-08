// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreDomain
import Network

private struct PreparedWebDAVUpload {
    let length: Int64
    let destination: URL
    let temporary: URL
    let existed: Bool
}

extension WebDAVTransferServer {
    func storeUpload(
        _ request: HTTPRequestHead,
        target: TransferPathGuard.ResolvedTarget,
        initialBody: Data,
        over connection: NWConnection
    ) async throws {
        let upload = try prepareUpload(request, target: target)
        try await receiveUpload(
            initialBody,
            length: upload.length,
            temporary: upload.temporary,
            destination: upload.destination,
            over: connection
        )
        try await respond(
            status: upload.existed ? 204 : 201,
            body: Data(),
            over: connection
        )
    }

    private func prepareUpload(
        _ request: HTTPRequestHead,
        target: TransferPathGuard.ResolvedTarget
    ) throws -> PreparedWebDAVUpload {
        let length = try uploadLength(request)
        guard length <= configuration.maximumUploadBytes else {
            throw HTTPFailure(status: 413, message: "Upload exceeds the configured size limit")
        }
        let fileName = try visibleFileName(target)
        let fileExtension = URL(fileURLWithPath: fileName).pathExtension.lowercased()
        guard TransferHubServer.allowedExtensions.contains(fileExtension) else {
            throw HTTPFailure(status: 415, message: "Unsupported file type")
        }
        let destination = target.url
        try fileManager.createDirectory(
            at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let existed = fileManager.fileExists(atPath: destination.path)
        let temporary = rootDirectory.appendingPathComponent(".dav-upload-\(UUID().uuidString)")
        guard fileManager.createFile(atPath: temporary.path, contents: nil) else {
            throw HTTPFailure(status: 500, message: "Could not stage the upload")
        }
        return PreparedWebDAVUpload(
            length: length,
            destination: destination,
            temporary: temporary,
            existed: existed
        )
    }

    private func uploadLength(_ request: HTTPRequestHead) throws -> Int64 {
        guard let lengthText = request.header("content-length"),
              let length = Int64(lengthText), length >= 0 else {
            throw HTTPFailure(status: 411, message: "A Content-Length header is required")
        }
        return length
    }

    private func visibleFileName(_ target: TransferPathGuard.ResolvedTarget) throws -> String {
        let fileName = target.components.last.map { URL(fileURLWithPath: $0).lastPathComponent } ?? ""
        guard !fileName.isEmpty, !fileName.hasPrefix(".") else {
            throw HTTPFailure(status: 400, message: "A visible file name is required")
        }
        return fileName
    }

    private func receiveUpload(
        _ initialBody: Data,
        length: Int64,
        temporary: URL,
        destination: URL,
        over connection: NWConnection
    ) async throws {
        do {
            let handle = try FileHandle(forWritingTo: temporary)
            defer { try? handle.close() }
            var remaining = length
            if !initialBody.isEmpty {
                let chunk = Data(initialBody.prefix(Int(min(Int64(initialBody.count), remaining))))
                try handle.write(contentsOf: chunk)
                remaining -= Int64(chunk.count)
            }
            try await appendUploadBody(remaining, to: handle, over: connection)
            try handle.close()
            if fileManager.fileExists(atPath: destination.path) {
                try fileManager.removeItem(at: destination)
            }
            try fileManager.moveItem(at: temporary, to: destination)
        } catch {
            try? fileManager.removeItem(at: temporary)
            throw error
        }
    }

    private func appendUploadBody(
        _ initialRemaining: Int64,
        to handle: FileHandle,
        over connection: NWConnection
    ) async throws {
        var remaining = initialRemaining
        while remaining > 0 {
            let chunk = try await readChunk(from: connection)
            let slice = chunk.count > remaining ? Data(chunk.prefix(Int(remaining))) : chunk
            try handle.write(contentsOf: slice)
            remaining -= Int64(slice.count)
        }
    }

}
