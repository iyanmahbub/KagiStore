//
//  CertificateSelfHeal.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// One signing identity a self-heal decision may consider.
///
/// It carries only what the decision needs — a stable reference, the
/// certificate fingerprint that binds a revocation answer to a certificate,
/// the team, the expiry and whether consent still stands. No key material,
/// no password, no profile bytes.
public struct SigningIdentityCandidate: Sendable, Equatable, Hashable {
    /// Stable, non-secret reference used by the store (a keychain label or
    /// fingerprint hex). It never contains the certificate itself.
    public let identifier: String
    /// SHA-256 of the certificate's DER, as the revocation answer identifies it.
    public let certificateFingerprint: Data
    /// Team the certificate was issued to, when it is known.
    public let teamIdentifier: String?
    /// Certificate expiry; `nil` means unbounded (no expiry could be read).
    public let notAfter: Date?
    /// Whether the user or the account session still approves this identity.
    public let isConsented: Bool
    /// Non-secret label for the screen.
    public let displayName: String?

    public init(
        identifier: String,
        certificateFingerprint: Data,
        teamIdentifier: String? = nil,
        notAfter: Date? = nil,
        isConsented: Bool = true,
        displayName: String? = nil
    ) {
        self.identifier = identifier
        self.certificateFingerprint = certificateFingerprint
        self.teamIdentifier = teamIdentifier
        self.notAfter = notAfter
        self.isConsented = isConsented
        self.displayName = displayName
    }

    /// The shared usability rule, fed with the revocation evidence the caller
    /// already holds for *this* certificate.
    public func availability(isRevoked: Bool) -> SigningIdentityAvailability.Snapshot {
        SigningIdentityAvailability.Snapshot(
            notAfter: notAfter, isRevoked: isRevoked, isConsented: isConsented)
    }
}

/// What to do when the identity behind an installed app stops being healthy.
///
/// The rule is deliberately narrow: only a *verified, fresh* revocation answer
/// may cause an automatic re-sign. An unanswered or unverifiable check is not
/// evidence that the certificate is bad, and swapping identities on a "could
/// not check" would turn a network hiccup into a different signature — so that
/// case stops and asks instead of healing itself.
///
/// A revoked certificate is never selected again, nor is a backup from another
/// team, an expired one, or one the user has not consented to.
public enum CertificateSelfHeal {
    /// Why healing started.
    public enum Reason: String, Sendable, Equatable, CaseIterable {
        /// The current certificate answered as revoked.
        case certificateRevoked
        /// Nothing to heal: the current certificate is verified and valid.
        case certificateHealthy

        public var title: String {
            switch self {
            case .certificateRevoked: return "The signing certificate was revoked"
            case .certificateHealthy: return "The signing certificate is healthy"
            }
        }
    }

    /// Why healing could not proceed. Every case is a surfaced answer, not a
    /// silent no-op: the caller shows it and keeps the installed build as it is.
    public enum Blocker: Sendable, Equatable {
        /// The revocation answer does not belong to this certificate.
        case responseForAnotherCertificate
        /// The responder answered, but the answer cannot be trusted yet.
        case unverified(detail: String)
        /// The check never produced an answer.
        case unknown(detail: String?)
        /// The certificate is revoked and no other identity can replace it.
        case revokedWithoutBackup
        /// A backup exists on paper but none of them may be used.
        case noUsableBackup([String])
        /// The identity the caller passed is not one it may re-sign with.
        case noConsent(identifier: String)
        /// The current identity expired; expiry is a renewal problem, not a heal.
        case currentExpired(notAfter: Date)

        public var title: String {
            switch self {
            case .responseForAnotherCertificate:
                return "The revocation answer is for a different certificate"
            case .unverified:
                return "The certificate status could not be verified"
            case .unknown:
                return "The certificate status is unknown"
            case .revokedWithoutBackup:
                return "The certificate was revoked and there is no backup identity"
            case .noUsableBackup:
                return "No backup identity is currently usable"
            case .noConsent(let identifier):
                return "Signing with \(identifier) has not been approved"
            case .currentExpired(let notAfter):
                let when = notAfter.formatted(date: .abbreviated, time: .omitted)
                return "The certificate expired on \(when)"
            }
        }

        /// What the caller should offer instead of an automatic re-sign.
        public var recovery: String {
            switch self {
            case .responseForAnotherCertificate, .unverified, .unknown:
                return "Check the certificate status again while online; nothing is changed "
                    + "until a verified answer arrives."
            case .revokedWithoutBackup:
                return "Import or create another certificate and profile, then re-sign the app."
            case .noUsableBackup:
                return "Approve a backup identity, or renew the certificate before re-signing."
            case .noConsent:
                return "Approve the identity for signing, then try again."
            case .currentExpired:
                return "Renew the certificate and profile; an expired certificate is not healed."
            }
        }
    }

    /// The decision, as a value the caller can show and act on.
    public enum Decision: Sendable, Equatable {
        /// The current certificate answered healthy: keep signing with it.
        case keepCurrent
        /// Re-sign with this backup identity, because the current one is revoked.
        case resign(with: SigningIdentityCandidate, reason: Reason)
        /// Stop and explain. Nothing is re-signed and the installed build is untouched.
        case blocked(Blocker)

        /// The identity a re-sign would use, when the decision is to re-sign.
        public var healedIdentity: SigningIdentityCandidate? {
            if case .resign(let identity, _) = self { return identity }
            return nil
        }

        /// Whether the caller should start a full re-sign now.
        public var requiresResign: Bool { healedIdentity != nil }
    }

    /// Decides what a revoked (or healthy) identity means for this install.
    ///
    /// - Parameters:
    ///   - current: the identity the installed app was signed with.
    ///   - revocation: the answer retrieved for `current`; `nil` means no check
    ///     was made at all.
    ///   - backups: every other identity the store knows about. The decision
    ///     picks at most one of them, deterministically.
    ///   - now: the instant the decision is made, for expiry checks.
    public static func decide(
        current: SigningIdentityCandidate,
        revocation: RevocationStatus?,
        backups: [SigningIdentityCandidate] = [],
        now: Date = Date(),
        freshness: TimeInterval = 15 * 60
    ) -> Decision {
        guard !current.identifier.isEmpty else {
            return .blocked(.unverified(detail: "the identity has no reference"))
        }
        guard let revocation else {
            return .blocked(.unknown(detail: nil))
        }
        // A check that never completed carries no certificate binding on
        // purpose. It is reported first, with the responder's own detail,
        // because that is the useful answer: nothing was learned.
        if case .couldntCheck = revocation.state {
            return .blocked(
                .unverified(
                    detail: revocation.detail ?? "the responder could not be reached"))
        }
        // A response only speaks for the certificate it names. Without a
        // fingerprint the answer is unauthenticated and cannot revoke anything.
        guard let fingerprint = revocation.certificateFingerprint else {
            return .blocked(
                .unverified(detail: "the responder answer is not bound to a certificate"))
        }
        guard fingerprint == current.certificateFingerprint else {
            return .blocked(.responseForAnotherCertificate)
        }
        // An unauthenticated or undated answer is a rumour, not evidence: it can
        // neither clear the identity nor start a re-sign.
        guard revocation.signatureVerified, revocation.producedAt != nil else {
            return .blocked(
                .unverified(detail: "the responder answer carries no verified signature"))
        }
        guard abs(now.timeIntervalSince(revocation.checkedAt)) <= freshness else {
            return .blocked(
                .unverified(detail: "the responder answer is older than the accepted window"))
        }

        switch revocation.state {
        case .valid:
            return .keepCurrent
        case .revoked:
            return healing(
                for: current, backups: backups, fingerprint: fingerprint, now: now)
        case .unknown:
            // The responder answered, but it does not know this certificate.
            // That is not a revocation and must not trigger a new signature.
            return .blocked(.unknown(detail: revocation.detail))
        case .couldntCheck:
            return .blocked(
                .unverified(
                    detail: revocation.detail ?? "the responder could not be reached"))
        }
    }

    private static func healing(
        for current: SigningIdentityCandidate,
        backups: [SigningIdentityCandidate],
        fingerprint: Data,
        now: Date
    ) -> Decision {
        if let notAfter = current.notAfter, notAfter <= now {
            // Expiry is renewal, not healing: a revoked *and* expired identity
            // still needs a new certificate, not a silent swap.
            return .blocked(.currentExpired(notAfter: notAfter))
        }
        guard !backups.isEmpty else {
            return .blocked(.revokedWithoutBackup)
        }
        let rejected: [String] =
            backups
            .filter { $0.certificateFingerprint == fingerprint }
            .map(\.identifier)
        let candidates = backups.filter { $0.certificateFingerprint != fingerprint }
        guard !candidates.isEmpty else {
            // Every backup is the revoked certificate under another name.
            return .blocked(.revokedWithoutBackup)
        }
        var unusable: [String] = rejected
        var usable: [SigningIdentityCandidate] = []
        for candidate in candidates {
            guard !candidate.identifier.isEmpty else { continue }
            let verdict = SigningIdentityAvailability.verdict(
                candidate.availability(isRevoked: false), at: now)
            switch verdict {
            case .usable:
                if let currentTeam = current.teamIdentifier,
                    let team = candidate.teamIdentifier,
                    team != currentTeam
                {
                    // A signature from another team is a different app identity;
                    // it is not a heal of this one.
                    unusable.append(candidate.identifier)
                    continue
                }
                usable.append(candidate)
            case .revoked, .notConsented, .expired:
                unusable.append(candidate.identifier)
            }
        }
        guard let chosen = preferred(usable) else {
            return .blocked(.noUsableBackup(unusable.sorted()))
        }
        return .resign(with: chosen, reason: .certificateRevoked)
    }

    /// Deterministic preference: the longest remaining validity wins, then the
    /// identifier so two callers with the same set always agree.
    private static func preferred(
        _ candidates: [SigningIdentityCandidate]
    ) -> SigningIdentityCandidate? {
        candidates.sorted { lhs, rhs in
            switch (lhs.notAfter, rhs.notAfter) {
            case let (left?, right?) where left != right:
                return left > right
            case (nil, _?):
                return true
            case (_?, nil):
                return false
            default:
                return lhs.identifier < rhs.identifier
            }
        }.first
    }
}
