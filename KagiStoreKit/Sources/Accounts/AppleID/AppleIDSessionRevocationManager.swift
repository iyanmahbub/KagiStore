//
//  AppleIDSessionRevocationManager.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import CryptoKit
import Foundation

/// In-memory generation fence for native Apple account operations.
///
/// A local sign-out invalidates the account and email generations before
/// deleting Keychain material. Any request that was already suspended at an
/// await boundary must re-check its captured generation before persisting a
/// response. This prevents a late GrandSlam/2FA/token response from silently
/// recreating a session after the user removed it.
///
/// This is local revocation only; it does not claim to revoke Apple's server
/// session. Generations are intentionally process-local and never persisted.
public actor AppleIDSessionRevocationManager {
    private var generations: [String: UInt64] = [:]

    public init() {}

    /// Returns the current generation for an opaque operation scope.
    public func generation(for scope: String) -> UInt64 {
        generations[scope] ?? 0
    }

    /// Advances a scope before credential deletion. Existing operations become
    /// stale immediately, including those whose network request cannot be
    /// cancelled by the underlying transport.
    @discardableResult
    public func invalidate(_ scope: String) -> UInt64 {
        let next = (generations[scope] ?? 0) &+ 1
        generations[scope] = next
        return next
    }

    public func isCurrent(_ generation: UInt64, for scope: String) -> Bool {
        (generations[scope] ?? 0) == generation
    }

    /// Stable, non-reversible identifier for a local audit event. Callers must
    /// never write the raw Apple ID, DSID, token or session cookie to logs.
    public nonisolated static func auditIdentifier(for scope: String) -> String {
        let digest = SHA256.hash(data: Data(scope.utf8))
        return digest.prefix(12).map { String(format: "%02x", $0) }.joined()
    }
}
