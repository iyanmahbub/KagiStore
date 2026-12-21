//
//  JobCancellationToken.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Thread-safe cancellation flag a running job polls.
public final class JobCancellationToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    public init() {}

    public var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    public func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    /// Throws `CancellationError` once `cancel()` has been called.
    public func throwIfCancelled() throws {
        if isCancelled {
            throw CancellationError()
        }
    }
}
