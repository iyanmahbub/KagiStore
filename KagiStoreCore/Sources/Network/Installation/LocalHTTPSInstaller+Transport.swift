// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreArchives
@preconcurrency import Network
import Security
import Storage

extension LocalHTTPSInstaller {
    func receiveRequest(
        _ connection: NWConnection,
        cancellation: OneShotConnectionCancellation
    ) async throws -> Data {
        let idleDeadline = clientIdleTimeout
        let timeoutTask = Task {
            do {
                try await Task.sleep(for: idleDeadline)
                guard !Task.isCancelled else { return }
                cancellation.cancel()
            } catch {
                // The request completed or serving was cancelled before the idle deadline.
            }
        }
        defer { timeoutTask.cancel() }

        var received = Data()
        let headerTerminator = Data("\r\n\r\n".utf8)
        while received.range(of: headerTerminator) == nil {
            try Task.checkCancellation()
            let chunk = try await receiveChunk(connection, cancellation: cancellation)
            received.append(chunk.data)
            guard received.count <= 32_768 else {
                throw KagiError.invalidInput("The HTTP request headers exceeded the configured limit.")
            }
            if received.range(of: headerTerminator) == nil, chunk.isComplete {
                throw LocalHTTPSClientError.disconnected
            }
        }
        return received
    }

    func receiveChunk(
        _ connection: NWConnection,
        cancellation: OneShotConnectionCancellation
    ) async throws -> (data: Data, isComplete: Bool) {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let completion = OneShotConnectionContinuation(continuation)
                connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { data, _, isComplete, error in
                    if let error {
                        completion.resume(throwing: error)
                    } else if let data, !data.isEmpty {
                        completion.resume(returning: (data, isComplete))
                    } else if isComplete {
                        completion.resume(throwing: LocalHTTPSClientError.disconnected)
                    } else {
                        completion.resume(throwing: KagiError.unavailable("The client sent an empty request chunk."))
                    }
                }
            }
        } onCancel: {
            cancellation.cancel()
        }
    }

    func send(status: Int, contentType: String, body: Data, over connection: NWConnection) async throws {
        try await sendHeaders(status: status, contentType: contentType, contentLength: body.count, over: connection)
        if !body.isEmpty {
            try await sendData(body, over: connection)
        }
    }

    func sendHeaders(
        status: Int,
        contentType: String,
        contentLength: Int,
        contentRange: String? = nil,
        acceptRanges: Bool = false,
        over connection: NWConnection
    ) async throws {
        let reason: String
        switch status {
        case 200: reason = "OK"
        case 206: reason = "Partial Content"
        case 404: reason = "Not Found"
        case 405: reason = "Method Not Allowed"
        case 416: reason = "Range Not Satisfiable"
        default: reason = "Bad Request"
        }
        var headers = [
            "HTTP/1.1 \(status) \(reason)",
            "Content-Type: \(contentType)",
            "Content-Length: \(contentLength)"
        ]
        if acceptRanges { headers.append("Accept-Ranges: bytes") }
        if let contentRange { headers.append("Content-Range: \(contentRange)") }
        headers.append("Connection: keep-alive")
        headers.append("Keep-Alive: timeout=30, max=100")
        headers.append("")
        let headerText = headers.joined(separator: "\r\n") + "\r\n"
        try await sendData(Data(headerText.utf8), over: connection)
    }

    func sendData(_ data: Data, over connection: NWConnection) async throws {
        let cancellation = connectionCancellations[ObjectIdentifier(connection)]
            ?? OneShotConnectionCancellation(connection)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let completion = OneShotConnectionContinuation(continuation)
                connection.send(content: data, completion: .contentProcessed { error in
                    if let error {
                        completion.resume(throwing: error)
                    } else {
                        completion.resume(returning: ())
                    }
                })
            }
        } onCancel: {
            cancellation.cancel()
        }
    }

    func publish(_ newState: LocalInstallationState) {
        state = newState
        for continuation in continuations.values {
            continuation.yield(newState)
        }
    }

    func removeContinuation(_ id: UUID) {
        continuations[id] = nil
    }
}

enum LocalHTTPSClientError: Error, Sendable {
    case disconnected
}

final class OneShotConnectionContinuation<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, any Error>?

    init(_ continuation: CheckedContinuation<Value, any Error>) {
        self.continuation = continuation
    }

    func resume(returning value: Value) {
        complete(.success(value))
    }

    func resume(throwing error: any Error) {
        complete(.failure(error))
    }

    private func complete(_ result: Result<Value, any Error>) {
        lock.lock()
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume(with: result)
    }
}

final class OneShotConnectionCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private let connection: NWConnection
    private var hasCancelled = false

    init(_ connection: NWConnection) {
        self.connection = connection
    }

    func cancel() {
        lock.lock()
        guard !hasCancelled else {
            lock.unlock()
            return
        }
        hasCancelled = true
        lock.unlock()
        connection.cancel()
    }
}
