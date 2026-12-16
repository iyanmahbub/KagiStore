// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreArchives
@preconcurrency import Network
import Security
import Storage

extension LocalHTTPSInstaller {
    func receiveRequest(_ connection: NWConnection) async throws -> Data {
        let idleDeadline = clientIdleTimeout
        let timeoutTask = Task {
            do {
                try await Task.sleep(for: idleDeadline)
                guard !Task.isCancelled else { return }
                connection.cancel()
            } catch {
                // The request completed or serving was cancelled before the idle deadline.
            }
        }
        defer { timeoutTask.cancel() }

        var received = Data()
        while received.range(of: Data("\r\n\r\n".utf8)) == nil {
            try Task.checkCancellation()
            received.append(try await receiveChunk(connection))
            guard received.count <= 32_768 else {
                throw KagiError.invalidInput("The HTTP request headers exceeded the configured limit.")
            }
        }
        return received
    }

    func receiveChunk(_ connection: NWConnection) async throws -> Data {
        defer { connection.stateUpdateHandler = nil }
        return try await withCheckedThrowingContinuation { continuation in
            let gate = LocalHTTPSContinuationGate()
            let finish: @Sendable (Result<Data, any Error>) -> Void = { result in
                guard gate.claim() else { return }
                continuation.resume(with: result)
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .failed(let error):
                    finish(.failure(error))
                case .cancelled:
                    finish(.failure(LocalHTTPSClientError.disconnected))
                default:
                    break
                }
            }
            connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { data, _, isComplete, error in
                if let error {
                    finish(.failure(error))
                } else if let data, !data.isEmpty {
                    finish(.success(data))
                } else if isComplete {
                    finish(.failure(LocalHTTPSClientError.disconnected))
                } else {
                    finish(.failure(KagiError.unavailable("The client sent an empty request chunk.")))
                }
            }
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
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            let gate = LocalHTTPSContinuationGate()
            connection.send(content: data, completion: .contentProcessed { error in
                guard gate.claim() else { return }
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            })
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

private final class LocalHTTPSContinuationGate: @unchecked Sendable {
    private let lock = NSLock()
    private var completed = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !completed else { return false }
        completed = true
        return true
    }
}
