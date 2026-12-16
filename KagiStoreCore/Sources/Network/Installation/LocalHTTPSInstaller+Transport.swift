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
        var received = Data()
        let headerTerminator = Data("\r\n\r\n".utf8)
        while received.range(of: headerTerminator) == nil {
            try Task.checkCancellation()
            let chunk = try await receiveChunk(connection, cancellation: cancellation, timeout: clientIdleTimeout)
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
        cancellation: OneShotConnectionCancellation,
        timeout: Duration? = nil
    ) async throws -> (data: Data, isComplete: Bool) {
        let completion = OneShotConnectionCompletion<(data: Data, isComplete: Bool)>(
            over: connection,
            cancellation: cancellation
        )
        if let timeout {
            let timeoutTask = Task {
                do {
                    try await Task.sleep(for: timeout)
                    completion.cancel(throwing: LocalHTTPSClientError.timedOut)
                } catch {
                    // The operation completed or was cancelled before its deadline.
                }
            }
            completion.installTimeoutTask(timeoutTask)
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard completion.install(continuation) else { return }
                completion.start {
                    LocalHTTPSReceiveCallback.start(on: connection, box: completion)
                }
            }
        } onCancel: {
            completion.cancel(throwing: CancellationError())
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
        let completion = OneShotConnectionCompletion<Void>(over: connection, cancellation: cancellation)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                guard completion.install(continuation) else { return }
                completion.start {
                    LocalHTTPSSendCallback.start(on: connection, data: data, box: completion)
                }
            }
        } onCancel: {
            completion.cancel(throwing: CancellationError())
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
    case timedOut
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
        // Detach first: cancel may synchronously or asynchronously re-enter the state callback.
        connection.stateUpdateHandler = nil
        connection.cancel()
    }
}

/// A compact one-shot continuation adapter for the actor-isolated listener startup gate.
final class OneShotConnectionContinuation<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, any Error>?

    init(_ continuation: CheckedContinuation<Value, any Error>) {
        self.continuation = continuation
    }

    func resume(returning value: Value) {
        finish(.success(value))
    }

    func resume(throwing error: any Error) {
        finish(.failure(error))
    }

    private func finish(_ result: Result<Value, any Error>) {
        lock.lock()
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume(with: result)
    }
}

private enum OneShotConnectionResult<Value: Sendable>: Sendable {
    case success(Value)
    case failure(any Error)

    func resume(_ continuation: CheckedContinuation<Value, any Error>) {
        switch self {
        case .success(let value): continuation.resume(returning: value)
        case .failure(let error): continuation.resume(throwing: error)
        }
    }
}

/// One lock arbitrates the callback, cancellation, timeout, and checked continuation for one
/// Network.framework operation. State is detached under the lock; cleanup and resume run outside it.
final class OneShotConnectionCompletion<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private let connection: NWConnection
    private let cancellation: OneShotConnectionCancellation
    private var continuation: CheckedContinuation<Value, any Error>?
    private var resultBeforeInstall: OneShotConnectionResult<Value>?
    private var timeoutTask: Task<Void, Never>?
    private var isCompleted = false

    init(over connection: NWConnection, cancellation: OneShotConnectionCancellation) {
        self.connection = connection
        self.cancellation = cancellation
    }

    /// Install before starting the Network operation. A prior cancellation is delivered here.
    @discardableResult
    func install(_ continuation: CheckedContinuation<Value, any Error>) -> Bool {
        lock.lock()
        guard !isCompleted else {
            let result = resultBeforeInstall
            resultBeforeInstall = nil
            lock.unlock()
            result?.resume(continuation)
            return false
        }
        self.continuation = continuation
        lock.unlock()
        return true
    }

    /// Checks the terminal state before starting; never hold the lock while Network.framework
    /// registration runs because it may invoke a state callback synchronously.
    func start(_ operation: () -> Void) {
        lock.lock()
        let shouldStart = !isCompleted
        lock.unlock()
        guard shouldStart else { return }
        operation()

        // Cancellation can win after the initial check but before callback registration. Recheck
        // only after Network.framework returns, keeping synchronous callbacks free to re-enter.
        lock.lock()
        let completedDuringStart = isCompleted
        lock.unlock()
        if completedDuringStart { connection.stateUpdateHandler = nil }
    }

    func installTimeoutTask(_ task: Task<Void, Never>) {
        lock.lock()
        guard !isCompleted else {
            lock.unlock()
            task.cancel()
            return
        }
        timeoutTask = task
        lock.unlock()
    }

    func resume(returning value: Value) {
        complete(.success(value), cancelConnection: false)
    }

    func resume(throwing error: any Error) {
        complete(.failure(error), cancelConnection: false)
    }

    func cancel(throwing error: any Error) {
        complete(.failure(error), cancelConnection: true)
    }

    @discardableResult
    private func complete(_ result: OneShotConnectionResult<Value>, cancelConnection: Bool) -> Bool {
        lock.lock()
        guard !isCompleted else {
            lock.unlock()
            return false
        }
        isCompleted = true
        let continuation = self.continuation
        self.continuation = nil
        resultBeforeInstall = continuation == nil ? result : nil
        let timeoutTask = self.timeoutTask
        self.timeoutTask = nil
        lock.unlock()

        timeoutTask?.cancel()
        if cancelConnection { cancellation.cancel() }
        if let continuation { result.resume(continuation) }
        return true
    }
}

private enum LocalHTTPSReceiveCallback {
    nonisolated static func start(
        on connection: NWConnection,
        box: OneShotConnectionCompletion<(data: Data, isComplete: Bool)>
    ) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { data, _, isComplete, error in
            if let error {
                box.resume(throwing: error)
            } else if let data, !data.isEmpty {
                box.resume(returning: (data: data, isComplete: isComplete))
            } else if isComplete {
                box.resume(throwing: LocalHTTPSClientError.disconnected)
            } else {
                box.resume(throwing: KagiError.unavailable("The client sent an empty request chunk."))
            }
        }
    }
}

private enum LocalHTTPSSendCallback {
    nonisolated static func start(
        on connection: NWConnection,
        data: Data,
        box: OneShotConnectionCompletion<Void>
    ) {
        connection.send(content: data, completion: .contentProcessed { error in
            if let error {
                box.resume(throwing: error)
            } else {
                box.resume(returning: ())
            }
        })
    }
}
