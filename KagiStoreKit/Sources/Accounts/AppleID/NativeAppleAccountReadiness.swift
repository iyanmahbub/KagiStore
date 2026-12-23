//
//  NativeAppleAccountReadiness.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Explicit gate for Apple Account credential UI. A configured endpoint alone
/// cannot enable sign-in; the injected authorizer must expose every required
/// runtime capability.
public enum NativeAppleAccountReadiness: Equatable, Sendable {
    case ready
    case nativeAuthorizerUnavailable
    case anisetteEndpointMissing

    public var isReady: Bool {
        if case .ready = self { return true }
        return false
    }

    public var userMessage: String? {
        switch self {
        case .ready:
            nil
        case .nativeAuthorizerUnavailable:
            "Native Apple Account authorization is unavailable. No password or verification code will be sent."
        case .anisetteEndpointMissing:
            "Configure a trusted Anisette endpoint before signing in."
        }
    }

    /// Readiness is derived from the actual injected native authorizer and its
    /// implemented capabilities—not from an Anisette URL or a caller-supplied
    /// `true` flag. RelayAccountAuthorizer does not conform to this protocol.
    public static func evaluate(
        authorizer: (any NativeAppleAccountAuthorizing)?,
        anisetteServerURL: URL?
    ) -> NativeAppleAccountReadiness {
        guard let authorizer, authorizer.capabilities.supportsCompleteSignIn else {
            return .nativeAuthorizerUnavailable
        }
        guard let anisetteServerURL,
            AnisetteServerURL.validatedServerURL(anisetteServerURL.absoluteString) != nil
        else {
            return .anisetteEndpointMissing
        }
        return .ready
    }
}
