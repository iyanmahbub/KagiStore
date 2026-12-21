//
//  SigningIdentityAvailability.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// One read path answering "is this identity usable right now?"
///
/// Signing preflight, update advertising, and download admission all
/// need the same answer, and they used to disagree: a fallback that
/// only looked at expiry let a revoked certificate sign, and an update
/// badge could advertise a build that signing would later refuse.
/// This helper is the shared rule for every surface; the full signing
/// preflight remains authoritative for a particular package.
///
/// Usable = consent **and** non-revoked **and** (unexpired or
/// unbounded). Evidence is returned instead of a bare boolean so call
/// sites can refuse with the reason that actually failed.
public enum SigningIdentityAvailability {
    /// Why an identity can or cannot be used, in evaluation order.
    public enum Verdict: Equatable, Sendable {
        /// Every leg passed.
        case usable
        /// The user or account session has not approved this identity.
        case notConsented
        /// The certificate authority revoked it; expiry is irrelevant.
        case revoked
        /// The certificate expired at this date.
        case expired(Date)
    }

    /// The three inputs of the rule, as a plain value.
    public struct Snapshot: Equatable, Sendable {
        /// Certificate expiry; `nil` means unbounded (no expiry read).
        public let notAfter: Date?
        /// Latest revocation answer for this certificate.
        public let isRevoked: Bool
        /// Whether the user or account session approves using it.
        public let isConsented: Bool

        public init(
            notAfter: Date?, isRevoked: Bool = false,
            isConsented: Bool = true
        ) {
            self.notAfter = notAfter
            self.isRevoked = isRevoked
            self.isConsented = isConsented
        }
    }

    /// Evaluates the shared rule. Revocation is authoritative first,
    /// then consent, then expiry — a revoked identity never reports a
    /// valid window no matter what the calendar says.
    public static func verdict(
        _ snapshot: Snapshot,
        at now: Date = Date()
    ) -> Verdict {
        if snapshot.isRevoked { return .revoked }
        if !snapshot.isConsented { return .notConsented }
        if let notAfter = snapshot.notAfter, notAfter <= now {
            return .expired(notAfter)
        }
        return .usable
    }

    /// True when the snapshot passes every leg of the rule.
    public static func isUsable(
        _ snapshot: Snapshot,
        at now: Date = Date()
    ) -> Bool {
        verdict(snapshot, at: now) == .usable
    }

    /// True when at least one snapshot in the set is usable — the
    /// single question update advertising and queue admission ask.
    public static func hasUsableIdentity(
        in snapshots: [Snapshot],
        at now: Date = Date()
    ) -> Bool {
        snapshots.contains { isUsable($0, at: now) }
    }

    /// The authorization window paired-device installation should use.
    /// An unusable identity has no valid window, so it is represented
    /// as already expired and blocked by the existing expiry guard
    /// instead of being treated as valid forever.
    public static func installationExpiry(
        _ snapshot: Snapshot,
        at now: Date = Date()
    ) -> Date? {
        guard isUsable(snapshot, at: now) else { return .distantPast }
        return snapshot.notAfter
    }

    /// Convenience: the snapshot for a stored signing identity.
    public static func snapshot(
        for identity: PKCS12Identity,
        isRevoked: Bool,
        isConsented: Bool = true
    ) -> Snapshot {
        Snapshot(
            notAfter: identity.notAfter,
            isRevoked: isRevoked,
            isConsented: isConsented)
    }
}
