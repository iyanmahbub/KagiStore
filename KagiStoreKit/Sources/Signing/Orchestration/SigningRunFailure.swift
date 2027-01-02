//
//  SigningRunFailure.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Structured terminal outcome when every attempted compatible signer failed.
/// Error details are for diagnostics; persistence consumers must sanitize them.
public struct SigningRunFailure: Error, LocalizedError, Equatable, Sendable {
    public let attemptedBackends: [SigningBackendSelection]
    /// Concrete backend that ran inside the final selected backend, when known.
    public let executedBackend: SigningBackendSelection?
    public let failures: [String]

    public init(
        attemptedBackends: [SigningBackendSelection],
        executedBackend: SigningBackendSelection? = nil,
        failures: [String]
    ) {
        self.attemptedBackends = attemptedBackends
        self.executedBackend = executedBackend
        self.failures = failures
    }

    public var errorDescription: String? {
        guard !attemptedBackends.isEmpty else {
            return "No compatible signing backend completed the request."
        }
        let names = attemptedBackends.map(\.displayName).joined(separator: " → ")
        let execution = executedBackend.map { " (\($0.displayName) executed)" } ?? ""
        let detail = failures.last ?? "The signing backend failed without a diagnostic."
        return "Signing failed using \(names)\(execution): \(detail)"
    }

    public var recoverySuggestion: String? {
        "Review the package, certificate, provisioning profile, and backend warnings. Retry only after correcting the reported issue."
    }
}
