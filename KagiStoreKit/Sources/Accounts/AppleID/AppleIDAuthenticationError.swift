//
//  AppleIDAuthenticationError.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import Foundation

/// Structured GrandSlam/HTTP authentication failure used to distinguish account errors from
/// Anisette endpoint failures without inspecting localized UI text.
public struct AppleIDAuthenticationError: LocalizedError, Equatable, Sendable {
    public enum Origin: String, Sendable, Equatable {
        case appleService
        case anisetteServer
    }

    public enum Kind: String, Sendable, Equatable {
        case invalidCredentials
        case invalidVerificationCode
        case twoFactorRequired
        case accountLocked
        case rateLimited
        case anisetteRejected
        case serverRejected
    }

    public let kind: Kind
    /// Identifies which service produced the response so endpoint health policy
    /// never mistakes an Apple account refusal for an Anisette server outage.
    public let origin: Origin
    public let httpStatusCode: Int?
    /// Raw GrandSlam `ec` value, retained as text because servers may send symbolic values such as `bad_request`.
    public let grandSlamCode: String?
    public let reason: String?

    public init(
        httpStatusCode: Int?,
        grandSlamCode: String?,
        reason: String?,
        origin: Origin = .appleService
    ) {
        self.origin = origin
        self.httpStatusCode = httpStatusCode
        self.grandSlamCode = grandSlamCode
        self.reason = reason
        switch Int(grandSlamCode ?? "") {
        case .some(-22406):
            kind = .invalidCredentials
        case .some(-21669), .some(-22421):
            kind = .invalidVerificationCode
        case .some(-20101):
            kind = .twoFactorRequired
        case .some(-20209), .some(-20751):
            kind = .accountLocked
        case .some(-22410), .some(-22411), .some(-21668), .some(-20102):
            kind = .rateLimited
        case .some(-27952), .some(-80045), .some(-80046), .some(-45061):
            kind = .anisetteRejected
        default:
            kind =
                (grandSlamCode?.localizedCaseInsensitiveContains("bad_request") == true
                    || reason?.localizedCaseInsensitiveContains("bad_request") == true)
                ? .anisetteRejected
                : .serverRejected
        }
    }

    /// Only endpoint/header rejection is eligible for trying another configured Anisette server.
    /// Invalid credentials, a locked account, rate limiting and a genuine 2FA challenge are
    /// always presented immediately: another server cannot change the outcome.
    public var shouldFailoverAnisetteServer: Bool {
        switch kind {
        case .invalidCredentials, .invalidVerificationCode, .twoFactorRequired, .accountLocked, .rateLimited:
            false
        case .anisetteRejected, .serverRejected:
            true
        }
    }

    public var errorDescription: String? {
        if httpStatusCode == 503 {
            return "Apple ID services are busy. Sign-in is paused for 10 minutes to avoid repeat requests."
        }
        switch kind {
        case .invalidCredentials:
            return details(fallback: "Incorrect Apple ID email or password.")
        case .invalidVerificationCode:
            return details(fallback: "The Apple verification code was rejected.")
        case .twoFactorRequired:
            return details(fallback: "Apple ID requires two-factor verification. Start a new sign-in to refresh the session.")
        case .accountLocked:
            return details(fallback: "This Apple ID is locked. Unlock it at iforgot.apple.com, then sign in again.")
        case .rateLimited:
            return details(fallback: "Apple is limiting sign-in attempts. Wait a few minutes before trying again.")
        case .anisetteRejected:
            return details(fallback: "The Anisette server rejected the authentication request.")
        case .serverRejected:
            return details(fallback: "Apple authentication request failed.")
        }
    }

    private func details(fallback: String) -> String {
        var parts: [String] = []
        if let httpStatusCode { parts.append("HTTP \(httpStatusCode)") }
        if let grandSlamCode { parts.append("Apple code \(grandSlamCode)") }
        if let reason, !reason.isEmpty { parts.append(reason) }
        return parts.isEmpty ? fallback : "\(fallback) (\(parts.joined(separator: ": ")))."
    }
}

struct AppleIDPostVerificationError: Error, LocalizedError {
    let stage: String
    let underlying: any Error

    var errorDescription: String? {
        "Apple ID verification completed, but the \(stage) step failed: \(underlying.localizedDescription). "
            + "The sign-in was stopped to avoid repeating two-factor authentication."
    }
}
