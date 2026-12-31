//
//  SelfHealingSigner.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import CryptoKit
import Foundation

/// Signing that survives its own certificate being revoked.
///
/// Apple revokes development certificates without warning, and every build
/// signed with one stops launching. Waiting for a human to notice, find another
/// certificate and press the button again is what this replaces: given the
/// verified revocation answer and the other identities the store already holds,
/// the signer either keeps the certificate it was given or re-signs with a
/// backup — and it names the blocker when it can do neither.
///
/// The decision itself is `CertificateSelfHeal`; this type is the part that
/// talks to a `CodeSigner`, so a refusal is a value and a heal is a second
/// signing pass with a different identity, never a silent success.
public actor SelfHealingSigner {
    private let signer: any CodeSigner

    public init(signer: any CodeSigner) {
        self.signer = signer
    }

    /// What one heal-aware signing pass produced.
    public enum Outcome: Sendable, Equatable {
        /// The request's own certificate was healthy; nothing was swapped.
        case signed(SigningResult)
        /// The current certificate was revoked and a backup signed instead.
        case healed(SigningResult, Healing)
        /// Nothing was signed. The reason is shown as-is.
        case refused(Refusal)

        public var result: SigningResult? {
            switch self {
            case .signed(let result), .healed(let result, _): return result
            case .refused: return nil
            }
        }

        public var healing: Healing? {
            if case .healed(_, let healing) = self { return healing }
            return nil
        }
    }

    /// Which identity replaced which, and why.
    public struct Healing: Sendable, Equatable {
        /// `stableReference` of the certificate that was revoked.
        public let from: String
        /// `stableReference` of the certificate that signed instead.
        public let to: String
        /// Why healing was attempted (`certificateRevoked` today).
        public let reason: String

        public init(from: String, to: String, reason: String) {
            self.from = from
            self.to = to
            self.reason = reason
        }
    }

    /// Why no signature was produced.
    public enum Refusal: Sendable, Equatable {
        /// `CertificateSelfHeal` refused, with its own typed blocker.
        case blocked(CertificateSelfHeal.Blocker)
        /// The chosen backup has no key material in the store any more.
        case backupNotAvailable(String)
        /// The backup has never been checked, so re-signing with it would be a
        /// guess. Eligibility would refuse it anyway; say so here instead.
        case backupWithoutVerifiedStatus(String)

        public var title: String {
            switch self {
            case .blocked(let blocker): return blocker.title
            case .backupNotAvailable: return "The backup certificate is no longer available"
            case .backupWithoutVerifiedStatus:
                return "The backup certificate has not been checked"
            }
        }

        public var recovery: String {
            switch self {
            case .blocked(let blocker): return blocker.recovery
            case .backupNotAvailable(let reference):
                return "Import \(reference) again, or create a new certificate, then re-sign."
            case .backupWithoutVerifiedStatus:
                return "Check the certificate status while online, then sign again."
            }
        }
    }

    /// Signs `request`, healing a revoked certificate from `backups` if the
    /// verified evidence says so.
    ///
    /// - Parameters:
    ///   - request: the prepared request. Its `revocationStatus` is the
    ///     evidence for its own identity; a status that is not verified,
    ///     not dated or not bound to that certificate cannot heal anything.
    ///   - backups: other identities the store holds, key material included.
    ///   - backupRevocations: the verified answer for each backup, keyed by
    ///     `PKCS12Identity.stableReference`.
    ///   - now: the instant the decision is made.
    public func sign(
        _ request: SigningRequest,
        backups: [PKCS12Identity] = [],
        backupRevocations: [String: RevocationStatus] = [:],
        now: Date = Date()
    ) async throws -> Outcome {
        let current = Self.candidate(for: request.identity)
        let candidates = backups.map(Self.candidate(for:))
        let decision = CertificateSelfHeal.decide(
            current: current,
            revocation: request.revocationStatus,
            backups: candidates,
            now: now)

        switch decision {
        case .keepCurrent:
            return .signed(try await signer.sign(request))

        case .blocked(let blocker):
            return .refused(.blocked(blocker))

        case .resign(let candidate, let reason):
            guard
                let identity = backups.first(where: {
                    $0.stableReference.caseInsensitiveCompare(candidate.identifier) == .orderedSame
                })
            else {
                return .refused(.backupNotAvailable(candidate.identifier))
            }
            guard let status = backupRevocations[identity.stableReference],
                status.isFreshVerifiedGood(for: identity.certificateDER)
            else {
                return .refused(.backupWithoutVerifiedStatus(identity.stableReference))
            }
            guard
                let healedRequest = request.replacingIdentity(
                    identity, revocationStatus: status)
            else {
                return .refused(.backupNotAvailable(identity.stableReference))
            }
            let result = try await signer.sign(healedRequest)
            return .healed(
                result,
                Healing(
                    from: current.identifier,
                    to: identity.stableReference,
                    reason: Self.describe(reason)))
        }
    }

    /// The store-facing view of one certificate.
    public static func candidate(for identity: PKCS12Identity) -> SigningIdentityCandidate {
        SigningIdentityCandidate(
            identifier: identity.stableReference,
            certificateFingerprint: Data(CryptoKit.SHA256.hash(data: identity.certificateDER)),
            teamIdentifier: identity.teamIdentifier,
            notAfter: identity.notAfter,
            isConsented: true,
            displayName: identity.commonName ?? identity.label)
    }

    private static func describe(_ reason: CertificateSelfHeal.Reason) -> String {
        switch reason {
        case .certificateRevoked: return "certificateRevoked"
        case .certificateHealthy: return "certificateHealthy"
        }
    }
}

extension SigningRequest {
    /// The same request signed by a different identity.
    ///
    /// A re-sign must not lose anything the caller configured — edits,
    /// injections, profile assignments, entitlements — so every field is
    /// carried over and only the identity pair changes. `nil` means the
    /// entitlement overrides could not be re-serialized, which would silently
    /// drop entitlements; refusing is the only honest answer.
    public func replacingIdentity(
        _ identity: PKCS12Identity,
        revocationStatus: RevocationStatus?
    ) -> SigningRequest? {
        guard let overrides = try? entitlementOverrides.propertyListValues() else {
            return nil
        }
        return SigningRequest(
            inputURL: inputURL,
            outputURL: outputURL,
            identity: identity,
            profile: profile,
            revocationStatus: revocationStatus,
            deviceUDID: deviceUDID,
            entitlementOverrides: overrides,
            increaseMemoryLimit: increaseMemoryLimit,
            identifierOverride: identifierOverride,
            edits: edits,
            injections: injections,
            injectionOptions: injectionOptions,
            appGroups: appGroups,
            extensionProfiles: extensionProfiles,
            profileAssignments: profileAssignments,
            progressHandler: progressHandler)
    }
}
