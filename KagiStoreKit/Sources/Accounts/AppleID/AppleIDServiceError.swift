//
//  AppleIDServiceError.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Errors used by the native Apple Account/Anisette transport layer.
/// Keeps the port independent of the removed KagiFoundation `KagiError` module.
public enum AppleIDServiceError: LocalizedError, Equatable, Sendable {
    case invalidInput(String)
    case unavailable(String)
    case verificationCompleted(String)
    case verificationChallengeExpired
    case tooManyPendingVerificationChallenges
    case sessionRefreshUnavailable
    case remoteRevocationUnavailable
    case sessionInvalidated

    public var errorDescription: String? {
        switch self {
        case let .invalidInput(message), let .unavailable(message),
            let .verificationCompleted(message):
            message
        case .verificationChallengeExpired:
            "This Apple verification request expired. Start sign-in again to request a fresh code."
        case .tooManyPendingVerificationChallenges:
            "Too many Apple verification requests are waiting. Cancel an existing request or try again shortly."
        case .sessionRefreshUnavailable:
            "Full Apple Account session refresh is unavailable until its authenticated Apple contract is verified. The existing session was not changed."
        case .remoteRevocationUnavailable:
            "Remote Apple Account revocation is unavailable until Apple documents a supported revocation contract. This device's saved credentials were not changed."
        case .sessionInvalidated:
            "This Apple account was signed out while the operation was running. Its late response was discarded; sign in again to continue."
        }
    }
}
