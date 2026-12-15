// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation

/// Retries only explicit transient network failures and transport timeouts.
public enum BackgroundSigningRetryPolicy {
    public static let maximumRetries = 2

    public static func shouldRetry(_ error: any Error) -> Bool {
        if let failure = error as? SigningJobFailure {
            switch failure {
            case .networkTimeout: return true
            case .deterministic: return false
            case .httpStatus, .cooldownGated: break
            }
        }
        if let statusFailure = error as? any HTTPStatusCodeProviding,
           let status = statusFailure.httpStatusCode {
            return (500..<600).contains(status) && status != 503
        }
        let value = error as NSError
        return value.domain == NSURLErrorDomain && value.code == NSURLErrorTimedOut
    }

    /// Executes one signing request with at most two exponential-backoff retries.
    public static func perform<T: Sendable>(
        maxRetries: Int = maximumRetries,
        baseDelay: Duration = .milliseconds(250),
        shouldRetry: @Sendable (any Error) -> Bool = BackgroundSigningRetryPolicy.shouldRetry,
        operation: @MainActor @Sendable () async throws -> T
    ) async throws -> T {
        var retries = 0
        while true {
            do {
                return try await operation()
            } catch {
                guard retries < max(0, maxRetries), shouldRetry(error) else { throw error }
                retries += 1
                let multiplier = Int64(1 << (retries - 1))
                let delay = baseDelay * multiplier
                try await Task.sleep(for: delay)
            }
        }
    }
}
