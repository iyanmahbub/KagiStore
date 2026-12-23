//
//  RetryPolicy.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Exponential backoff with a hard attempt ceiling and delay cap.
public struct RetryPolicy: Sendable, Equatable {
    public let maxAttempts: Int
    public let baseDelay: TimeInterval
    public let maxDelay: TimeInterval

    public init(
        maxAttempts: Int = 3,
        baseDelay: TimeInterval = 2,
        maxDelay: TimeInterval = 60
    ) {
        precondition(maxAttempts >= 1, "at least one attempt is allowed")
        precondition(
            baseDelay.isFinite && baseDelay > 0,
            "base delay must be finite and positive")
        precondition(
            maxDelay.isFinite && maxDelay > 0,
            "maximum delay must be finite and positive")
        self.maxAttempts = maxAttempts
        self.baseDelay = baseDelay
        self.maxDelay = maxDelay
    }

    /// Whether attempt number `attempt` (1-based) may run.
    public func shouldRetry(attempt: Int) -> Bool {
        attempt >= 1 && attempt < maxAttempts
    }

    /// Delay before the next attempt, or `nil` once exhausted.
    /// Attempt 1 waits `baseDelay`, each following attempt doubles,
    /// and nothing waits longer than `maxDelay`.
    public func delay(beforeAttempt attempt: Int) -> TimeInterval? {
        guard shouldRetry(attempt: attempt) else { return nil }
        let exponent = max(0, attempt - 1)
        let raw = baseDelay * pow(2, Double(exponent))
        return min(raw, maxDelay)
    }
}
