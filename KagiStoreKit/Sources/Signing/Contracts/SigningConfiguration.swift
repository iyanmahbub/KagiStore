//
//  SigningConfiguration.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Policy that governs how a signing run picks and runs its signer.
public struct SigningConfiguration: Sendable, Codable, Equatable {
    /// Which of the three signing engines to use; Core is the default.
    public var selection: SigningBackendSelection
    /// Opt-in capability fallback before execution. Runtime failures never retry.
    public var allowFallback: Bool
    /// Run post-sign verification before reporting success.
    public var verifyAfterSigning: Bool

    public init(
        selection: SigningBackendSelection = .core,
        allowFallback: Bool = false,
        verifyAfterSigning: Bool = true
    ) {
        self.selection = selection
        self.allowFallback = allowFallback
        self.verifyAfterSigning = verifyAfterSigning
    }

    public static let `default` = SigningConfiguration()
}
