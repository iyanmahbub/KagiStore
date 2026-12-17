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
        cancellation: OneShotConnectionCancellation,
        sessionID: UUID
    ) async throws -> Data {
        let headerRead = LocalHTTPSHeaderReadState(
            connection: connection,
            cancellation: cancellation,
            sessionID: sessionID,
            registry: connectionRegistry,
            installer: self
        )
        while !headerRead.hasTerminator {
            try Task.checkCancellation()
            let chunk = try await receiveChunk(
                connection,
                cancellation: cancellation,
                headerReadState: headerRead
            )
            let received = headerRead.snapshot()
            guard received.count <= 32_768 else {
                throw KagiError.invalidInput("The HTTP request headers exceeded the configured limit.")
            }
            if headerRead.hasTerminator { return received }
            if chunk.isComplete { throw LocalHTTPSClientError.disconnected }
        }
        return headerRead.snapshot()
    }

    func receiveChunk(
        _ connection: NWConnection,
        cancellation: OneShotConnectionCancellation,
        timeout: Duration? = nil,
        headerReadState: LocalHTTPSHeaderReadState? = nil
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
                    LocalHTTPSReceiveCallback.start(
                        on: connection,
                        box: completion,
                        headerReadState: headerReadState
                    )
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

    func cancel() { finish(force: false) }

    func forceCancel() { finish(force: true) }

    private func finish(force: Bool) {
        lock.lock()
        guard !hasCancelled else {
            lock.unlock()
            return
        }
        hasCancelled = true
        lock.unlock()
        // Detach first: cancellation may synchronously or asynchronously re-enter the state callback.
        connection.stateUpdateHandler = nil
        if force { connection.forceCancel() }
        else { connection.cancel() }
    }
}

/// Synchronous admission/lifecycle gate for listener callbacks, which arrive outside the actor.
/// Entries are installed before dispatching to `LocalHTTPSInstaller`, so stop cannot miss a
/// connection accepted concurrently with actor scheduling.
final class LocalHTTPSConnectionRegistry: @unchecked Sendable {
    struct Entry: @unchecked Sendable {
        let sessionID: UUID
        let connection: NWConnection
        let cancellation: OneShotConnectionCancellation
        var deadline: (any DispatchSourceTimer)?
    }

    private let lock = NSLock()
    private var activeSessionID: UUID?
    private var entries: [ObjectIdentifier: Entry] = [:]

    func beginSession(_ sessionID: UUID) {
        lock.lock()
        activeSessionID = sessionID
        entries.removeAll()
        lock.unlock()
    }

    @discardableResult
    func register(_ entry: Entry) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard activeSessionID == entry.sessionID else { return false }
        entries[ObjectIdentifier(entry.connection)] = entry
        return true
    }

    func contains(_ connection: NWConnection, sessionID: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return entries[ObjectIdentifier(connection)]?.sessionID == sessionID
    }

    var activeConnections: [NWConnection] {
        lock.lock()
        defer { lock.unlock() }
        return entries.values.map(\.connection)
    }

    /// Stops the header timer but keeps the live connection registered for response handling.
    func cancelHeaderDeadline(for connection: NWConnection, sessionID: UUID) {
        lock.lock()
        let id = ObjectIdentifier(connection)
        let timer = entries[id]?.deadline
        if var entry = entries[id], entry.sessionID == sessionID {
            entry.deadline = nil
            entries[id] = entry
        }
        lock.unlock()
        timer?.cancel()
    }

    /// Claims only a still-armed deadline. This prevents a timer callback already queued on
    /// Network's dispatch queue from expiring a request after complete headers cancelled it.
    func expire(_ connection: NWConnection, sessionID: UUID) -> Entry? {
        lock.lock()
        let id = ObjectIdentifier(connection)
        guard let entry = entries[id], entry.sessionID == sessionID, entry.deadline != nil else {
            lock.unlock()
            return nil
        }
        entries[id] = nil
        lock.unlock()
        return entry
    }

    /// Removes a connection once. The returned entry owns all cleanup for its timer/cancellation.
    func release(_ connection: NWConnection, sessionID: UUID) -> Entry? {
        lock.lock()
        let id = ObjectIdentifier(connection)
        guard let entry = entries[id], entry.sessionID == sessionID else {
            lock.unlock()
            return nil
        }
        entries[id] = nil
        lock.unlock()
        return entry
    }

    /// Atomically closes admission and takes all currently accepted connections for stop().
    func stopSession(expectedSessionID: UUID?) -> [Entry] {
        lock.lock()
        if let expectedSessionID, activeSessionID != expectedSessionID {
            lock.unlock()
            return []
        }
        activeSessionID = nil
        let snapshot = Array(entries.values)
        entries.removeAll()
        lock.unlock()
        return snapshot
    }
}

/// Thread-safe header accumulator shared with Network.framework's receive callback.
final class LocalHTTPSHeaderReadState: @unchecked Sendable {
    private let lock = NSLock()
    private let connection: NWConnection
    private let cancellation: OneShotConnectionCancellation
    private let sessionID: UUID
    private let registry: LocalHTTPSConnectionRegistry
    private weak var installer: LocalHTTPSInstaller?
    private let terminator = Data("\r\n\r\n".utf8)
    private var received = Data()

    init(
        connection: NWConnection,
        cancellation: OneShotConnectionCancellation,
        sessionID: UUID,
        registry: LocalHTTPSConnectionRegistry,
        installer: LocalHTTPSInstaller
    ) {
        self.connection = connection
        self.cancellation = cancellation
        self.sessionID = sessionID
        self.registry = registry
        self.installer = installer
    }

    var hasTerminator: Bool {
        lock.lock()
        defer { lock.unlock() }
        return received.range(of: terminator) != nil
    }

    func append(_ content: Data?) -> (count: Int, hasTerminator: Bool) {
        lock.lock()
        if let content, !content.isEmpty { received.append(content) }
        let result = (received.count, received.range(of: terminator) != nil)
        lock.unlock()
        return result
    }

    func snapshot() -> Data {
        lock.lock()
        defer { lock.unlock() }
        return received
    }

    func cancelDeadline() {
        registry.cancelHeaderDeadline(for: connection, sessionID: sessionID)
    }

    func release() {
        LocalHTTPSConnectionRelease.release(
            connection,
            cancellation: cancellation,
            sessionID: sessionID,
            registry: registry,
            installer: installer
        )
    }
}

/// Shared terminal path for receive EOF, connection state changes, and header deadlines.
enum LocalHTTPSConnectionRelease {
    nonisolated static func release(
        _ connection: NWConnection,
        cancellation: OneShotConnectionCancellation,
        sessionID: UUID,
        registry: LocalHTTPSConnectionRegistry,
        installer: LocalHTTPSInstaller?
    ) {
        guard let entry = registry.release(connection, sessionID: sessionID) else {
            cancellation.forceCancel()
            return
        }
        finish(entry, installer: installer)
    }

    nonisolated static func finish(
        _ entry: LocalHTTPSConnectionRegistry.Entry,
        installer: LocalHTTPSInstaller?
    ) {
        entry.deadline?.cancel()
        Task { await installer?.connectionWasReleased(entry.connection) }
        entry.cancellation.forceCancel()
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
        box: OneShotConnectionCompletion<(data: Data, isComplete: Bool)>,
        headerReadState: LocalHTTPSHeaderReadState?
    ) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { data, _, isComplete, error in
            if let headerReadState {
                let headerState = headerReadState.append(data)
                if headerState.hasTerminator {
                    headerReadState.cancelDeadline()
                } else if isComplete || error != nil || (data?.isEmpty ?? true) {
                    headerReadState.release()
                    box.resume(throwing: LocalHTTPSClientError.disconnected)
                    return
                }
            }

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
