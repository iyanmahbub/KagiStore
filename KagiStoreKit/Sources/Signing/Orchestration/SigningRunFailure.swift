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
    public let failures: [String]

    public init(attemptedBackends: [SigningBackendSelection], failures: [String]) {
        self.attemptedBackends = attemptedBackends
        self.failures = failures
    }

    public var errorDescription: String? {
        guard !attemptedBackends.isEmpty else {
            return "No compatible signing backend completed the request."
        }
        let names = attemptedBackends.map(\.displayName).joined(separator: " → ")
        let detail = failures.last ?? "The signing backend failed without a diagnostic."
        return "Signing failed after trying \(names): \(detail)"
    }

    public var recoverySuggestion: String? {
        "Review the package, certificate, provisioning profile, and backend warnings. Retry only after correcting the reported issue."
    }
}
