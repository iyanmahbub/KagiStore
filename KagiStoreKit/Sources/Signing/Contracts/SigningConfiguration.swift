//
//  SigningConfiguration.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Policy that governs how a signing run picks and runs its signer.
public struct SigningConfiguration: Sendable, Codable, Equatable {
    /// Which signer to use; `.automatic` walks the compatibility table.
    public var selection: SigningBackendSelection
    /// Whether an unsupported explicit capability request may resolve to
    /// one compatible backend before execution. Runtime failures never retry.
    public var allowFallback: Bool
    /// Run post-sign verification before reporting success.
    public var verifyAfterSigning: Bool

    public init(
        selection: SigningBackendSelection = .automatic,
        allowFallback: Bool = true,
        verifyAfterSigning: Bool = true
    ) {
        self.selection = selection
        self.allowFallback = allowFallback
        self.verifyAfterSigning = verifyAfterSigning
    }

    public static let `default` = SigningConfiguration()
}
