// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Network

/// Socket primitives for the transfer server: request-head framing, chunk reads, and
/// response writes. Split out so the routing logic in `TransferHubServer.swift` stays
/// focused on HTTP semantics rather than `NWConnection` plumbing.
extension TransferHubServer {
    func receiveChunk(from connection: NWConnection) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            TransferHubNetworkCallbacks.receive(connection, continuation: continuation)
        }
    }

    func sendResponse(
        status: Int,
        headers: [String: String] = [:],
        body: Data,
        contentLength: Int? = nil,
        over connection: NWConnection
    ) async throws {
        let payload = HTTPResponseWriter.data(status: status,
                                              headers: headers,
                                              body: body,
                                              contentLength: contentLength)
        try await sendData(payload, over: connection)
    }

    func sendHeaders(
        status: Int,
        headers: [String: String],
        contentLength: Int,
        over connection: NWConnection
    ) async throws {
        let payload = HTTPResponseWriter.data(
            status: status,
            headers: headers,
            body: Data(),
            contentLength: contentLength
        )
        try await sendData(payload, over: connection)
    }

    func sendData(_ data: Data, over connection: NWConnection) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            TransferHubNetworkCallbacks.send(data, over: connection, continuation: continuation)
        }
    }

}


private enum TransferHubNetworkCallbacks {
    nonisolated static func receive(
        _ connection: NWConnection,
        continuation: CheckedContinuation<Data, any Error>
    ) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, isComplete, error in
            if let error { continuation.resume(throwing: error) }
            else if let data, !data.isEmpty { continuation.resume(returning: data) }
            else if isComplete {
                continuation.resume(throwing: HTTPFailure(status: 400, message: "The client closed the request early"))
            } else {
                continuation.resume(throwing: HTTPFailure(
                    status: 400,
                    message: "The client sent an empty request chunk"
                ))
            }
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
