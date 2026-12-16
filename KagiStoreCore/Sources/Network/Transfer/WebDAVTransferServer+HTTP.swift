// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import Network

extension WebDAVTransferServer {
    func readRequest(from connection: NWConnection) async throws -> (HTTPRequestHead, Data) {
        var buffer = Data()
        let delimiter = Data("\r\n\r\n".utf8)
        while buffer.range(of: delimiter) == nil {
            guard buffer.count <= 32_768 else {
                throw HTTPFailure(status: 431, message: "Request headers are too large")
            }
            buffer.append(try await readChunk(from: connection))
        }
        guard let range = buffer.range(of: delimiter),
              let requestText = String(
                  bytes: buffer.subdata(in: buffer.startIndex..<range.lowerBound),
                  encoding: .utf8
              ),
              let head = HTTPRequestHead.parse(requestText) else {
            throw HTTPFailure(status: 400, message: "Malformed request")
        }
        return (head, buffer.subdata(in: range.upperBound..<buffer.endIndex))
    }

    func readChunk(from connection: NWConnection) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            WebDAVNetworkCallbacks.receive(connection, continuation: continuation)
        }
    }

    func respond(
        status: Int,
        headers: [String: String] = [:],
        body: Data,
        contentLength: Int? = nil,
        over connection: NWConnection
    ) async throws {
        let response = HTTPResponseWriter.data(
            status: status,
            headers: headers,
            body: body,
            contentLength: contentLength
        )
        try await send(response, over: connection)
    }

    func send(_ data: Data, over connection: NWConnection) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            WebDAVNetworkCallbacks.send(data, over: connection, continuation: continuation)
        }
    }
}


private enum WebDAVNetworkCallbacks {
    nonisolated static func receive(
        _ connection: NWConnection,
        continuation: CheckedContinuation<Data, any Error>
    ) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, isComplete, error in
            if let error { continuation.resume(throwing: error) }
            else if let data, !data.isEmpty { continuation.resume(returning: data) }
            else if isComplete { continuation.resume(returning: Data()) }
            else { continuation.resume(throwing: HTTPFailure(status: 400, message: "Incomplete request body")) }
        }
    }

    nonisolated static func send(
        _ data: Data,
        over connection: NWConnection,
        continuation: CheckedContinuation<Void, any Error>
    ) {
        connection.send(content: data, completion: .contentProcessed { error in
            if let error { continuation.resume(throwing: error) }
            else { continuation.resume() }
        })
    }
}
