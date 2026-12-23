//
//  CodeSigner.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// The signing signer contract.
///
/// Three signers implement it — Core, Standard, and Native — each with
/// its own capability set and verification depth. Callers never reach
/// for a concrete signer directly: `SignerSelector` resolves the
/// request's required capabilities to a signer and fails closed when
/// none qualifies.
public protocol CodeSigner: Sendable {
    /// Which selection slot this signer occupies.
    var id: SigningBackendSelection { get }
    /// Human-readable name for logs and UI.
    var displayName: String { get }
    /// What this signer can do; selection fails closed against it.
    var capabilities: SigningCapabilities { get }
    /// Runs the full resigning pipeline for one request.
    func sign(_ request: SigningRequest) async throws -> SigningResult
}

public extension CodeSigner {
    /// True when the signer declares every capability in `required`.
    func supports(_ required: SigningCapabilities) -> Bool {
        required.isSubset(of: capabilities)
    }
}
