//
//  DownloadAdmission.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// The single identity rule for admitting a download that will be
/// signed after the transfer.
///
/// Two things go wrong without it: a queue row is created for work
/// whose signing material will later be refused (the row then lies
/// about progress that can never finish), and a run can be admitted
/// against one identity object but signed with another — for example
/// after the certificate was re-imported mid-download, which replaces
/// the stored instance even though the bytes look identical.
///
/// The rule therefore compares by object identity (`===`, never by
/// value) and then applies the shared availability verdict, returning
/// a typed refusal either way.
public struct DownloadAdmission: Sendable {
    /// Why admission was refused; every case is evidence the caller
    /// can show instead of a silent no-op row.
    public enum Refusal: Error, Equatable, Sendable {
        /// No identity was handed to the rule at all.
        case identityMissing
        /// The candidate is not the registered object — a different
        /// instance, even when the certificate bytes match.
        case identityNotRegistered
        /// The registered object exists but fails the shared rule.
        case unusable(SigningIdentityAvailability.Verdict)

        /// User-facing evidence for the refusal.
        public var detail: String {
            switch self {
            case .identityMissing:
                return "No signing identity was selected for this install."
            case .identityNotRegistered:
                return "The signing identity changed while the package was "
                    + "preparing. Start the install again."
            case .unusable(.revoked):
                return "The signing certificate has been revoked."
            case .unusable(.notConsented):
                return "The signing identity has not been approved for use."
            case .unusable(.expired(let date)):
                return "The signing certificate expired on "
                    + date.formatted(date: .abbreviated, time: .omitted) + "."
            case .unusable(.usable):
                return "The signing identity is not usable for this install."
            }
        }
    }

    /// The only object this admission will ever admit.
    public let registered: PKCS12Identity

    public init(registering registered: PKCS12Identity) {
        self.registered = registered
    }

    /// Runs the rule: `candidate` must be the registered instance and
    /// must pass availability. Returns the admitted identity or the
    /// typed refusal.
    public func admit(
        _ candidate: PKCS12Identity?,
        isRevoked: Bool = false,
        isConsented: Bool = true,
        at now: Date = Date()
    ) -> Result<PKCS12Identity, Refusal> {
        guard let candidate else { return .failure(.identityMissing) }
        guard candidate === registered else {
            return .failure(.identityNotRegistered)
        }
        let snapshot = SigningIdentityAvailability.snapshot(
            for: candidate, isRevoked: isRevoked, isConsented: isConsented)
        switch SigningIdentityAvailability.verdict(snapshot, at: now) {
        case .usable:
            return .success(candidate)
        case let verdict:
            return .failure(.unusable(verdict))
        }
    }
}
