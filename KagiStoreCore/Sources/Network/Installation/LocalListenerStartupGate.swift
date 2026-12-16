// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Resolves exactly once when a local listener becomes ready, fails, is cancelled, or exceeds its
/// startup deadline. Kept independent from Network.framework so readiness races are unit-testable.
actor LocalListenerStartupGate {
    enum Failure: LocalizedError, Equatable, Sendable {
        case timedOut
        case cancelled
        case invalidPort
        case listenerFailed(String)
        case alreadyWaiting

        var errorDescription: String? {
            switch self {
            case .timedOut:
                "The local HTTPS listener did not become ready before the startup deadline."
            case .cancelled:
                "Local HTTPS listener startup was cancelled."
            case .invalidPort:
                "The local HTTPS listener became ready without a usable port."
            case .listenerFailed(let message):
                "The local HTTPS listener failed to start: \(message)"
            case .alreadyWaiting:
                "A local HTTPS listener startup wait is already active."
            }
        }
    }

    private let timeout: Duration
    private var continuation: OneShotConnectionContinuation<UInt16>?
    private var result: Result<UInt16, Failure>?
    private var timeoutTask: Task<Void, Never>?

    init(timeout: Duration) {
        self.timeout = timeout
    }

    func waitForPort() async throws -> UInt16 {
        if let result { return try result.get() }
        guard continuation == nil else { throw Failure.alreadyWaiting }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                self.continuation = OneShotConnectionContinuation(continuation)
                let timeout = self.timeout
                timeoutTask = Task { [weak self] in
                    do {
                        try await Task.sleep(for: timeout)
                    } catch {
                        return
                    }
                    await self?.finish(.failure(.timedOut))
                }
            }
        } onCancel: {
            Task { await self.cancel() }
        }
    }

    func hasPendingWaiter() -> Bool {
        continuation != nil
    }

    func listenerBecameReady(port: UInt16?) {
        guard let port, port > 0 else {
            finish(.failure(.invalidPort))
            return
        }
        finish(.success(port))
    }

    func listenerFailed(_ message: String) {
        finish(.failure(.listenerFailed(message)))
    }

    func listenerWasCancelled() {
        finish(.failure(.cancelled))
    }

    func cancel() {
        finish(.failure(.cancelled))
    }

    private func finish(_ result: Result<UInt16, Failure>) {
        guard self.result == nil else { return }
        self.result = result
        timeoutTask?.cancel()
        timeoutTask = nil
        guard let continuation else { return }
        self.continuation = nil
        switch result {
        case .success(let port):
            continuation.resume(returning: port)
        case .failure(let failure):
            continuation.resume(throwing: failure)
        }
    }
}
