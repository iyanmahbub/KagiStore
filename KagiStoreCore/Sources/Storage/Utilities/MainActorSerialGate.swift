// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Admits one job at a time in arrival order, for work that must not overlap, such as signing.
@MainActor
public final class MainActorSerialGate {
    private var isBusy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    public init() {}

    /// Returns once no other job holds the gate. Every `acquire()` needs a matching `release()`.
    public func acquire() async {
        guard isBusy else {
            isBusy = true
            return
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            waiters.append(continuation)
        }
    }

    /// Hands the gate to the longest-waiting job, or opens it when nobody is waiting.
    public func release() {
        guard !waiters.isEmpty else {
            isBusy = false
            return
        }
        waiters.removeFirst().resume()
    }
}
