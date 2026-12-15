// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Actor-isolated FIFO for background signing work that must not overlap.
public actor MainActorSerialGate {
    private var isBusy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    public init() {}

    public var waitingJobCount: Int { waiters.count }

    /// Holds the FIFO permit for the full async operation, including actor reentrancy points.
    public func run<T: Sendable>(
        _ operation: @MainActor @Sendable () async throws -> T
    ) async rethrows -> T {
        await acquire()
        do {
            let result = try await operation()
            release()
            return result
        } catch {
            release()
            throw error
        }
    }

    /// Returns after this job reaches the front of the FIFO.
    public func acquire() async {
        guard !isBusy else {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                waiters.append(continuation)
            }
            return
        }
        isBusy = true
    }

    /// Hands the permit to the longest-waiting job, or opens the gate when nobody is waiting.
    public func release() {
        guard !waiters.isEmpty else {
            isBusy = false
            return
        }
        waiters.removeFirst().resume()
    }
}
