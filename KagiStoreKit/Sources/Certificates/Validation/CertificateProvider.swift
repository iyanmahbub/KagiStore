//
//  CertificateProvider.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Answers "can this certificate sign an app right now?", and why not.
///
/// Signing already refused expired certificates inside the per-package preflight, but the
/// answer was scattered: expiry in one guard, key availability inferred from an import,
/// the certificate's purpose never checked at all, and the reason surfaced as a single
/// string produced at the point of failure. This is the one place that answers it, from
/// evidence that can be inspected without a platform key handle — which is also what makes
/// it testable.
///
/// Nothing here reads a private key. An identity whose key was never proved to match its
/// certificate is reported as unusable, because signing with it would produce a signature
/// that cannot verify, and that is worse than refusing.
public enum CertificateProvider {

    /// The public facts a decision needs, and nothing else.
    ///
    /// Built from `PKCS12Identity` in production. It is a plain value so tests can state a
    /// certificate's properties directly; such a value is a description of a certificate,
    /// not a certificate, and no test in this repository claims otherwise.
    public struct Evidence: Equatable, Sendable {
        public let commonName: String?
        public let teamIdentifier: String?
        public let notBefore: Date?
        public let notAfter: Date?
        public let keyStatus: PKCS12Identity.SigningKeyStatus
        /// True only when the private key's public part was matched to this certificate.
        public let keyPairVerified: Bool
        public let certificateDER: Data
        public let certificateChainByteCount: Int

        public init(
            commonName: String?, teamIdentifier: String?, notBefore: Date?, notAfter: Date?,
            keyStatus: PKCS12Identity.SigningKeyStatus, keyPairVerified: Bool,
            certificateDER: Data, certificateChainByteCount: Int
        ) {
            self.commonName = commonName
            self.teamIdentifier = teamIdentifier
            self.notBefore = notBefore
            self.notAfter = notAfter
            self.keyStatus = keyStatus
            self.keyPairVerified = keyPairVerified
            self.certificateDER = certificateDER
            self.certificateChainByteCount = certificateChainByteCount
        }

        public init(identity: PKCS12Identity) {
            self.init(
                commonName: identity.commonName,
                teamIdentifier: identity.teamIdentifier,
                notBefore: identity.notBefore,
                notAfter: identity.notAfter,
                keyStatus: identity.signingKeyStatus,
                keyPairVerified: identity.certificateKeyMatchVerified,
                certificateDER: identity.certificateDER,
                certificateChainByteCount: identity.certificateChain.reduce(0) { $0 + $1.count })
        }
    }

    /// What a certificate is for, as far as its own label says.
    ///
    /// Apple's certificate names carry their purpose as a prefix. That is a naming
    /// convention, not a signed property, so an unrecognised name is a warning and only a
    /// name that is plainly for something else is a refusal.
    public enum Purpose: Equatable, Sendable {
        case development
        case distribution
        /// A code-signing purpose whose label is outside the two families above.
        case codeSigning
        /// Named for something that is not app code signing.
        case notCodeSigning(String)
        /// No recognisable purpose. Not a reason to refuse on its own.
        case unrecognized
    }

    public enum Issue: Equatable, Sendable {
        case notYetValid(Date)
        case expired(Date)
        case notWithinAnyValidityWindow
        case privateKeyUnavailable
        case privateKeyNotVerified
        case unsupportedKeyAlgorithm(String)
        case missingTeamIdentifier
        case purposeNotCodeSigning(String)
        case emptyCertificateChain
        case notAuthorizedByProfile(profileUUID: String)

        /// Whether this issue prevents signing outright.
        public var isBlocking: Bool {
            switch self {
            case .notYetValid, .expired, .notWithinAnyValidityWindow, .privateKeyUnavailable,
                .privateKeyNotVerified, .unsupportedKeyAlgorithm, .missingTeamIdentifier,
                .purposeNotCodeSigning, .emptyCertificateChain, .notAuthorizedByProfile:
                return true
            }
        }

        public var description: String {
            switch self {
            case .notYetValid(let date):
                return "The certificate is not valid until \(Self.day(date))."
            case .expired(let date):
                return "The certificate expired on \(Self.day(date))."
            case .notWithinAnyValidityWindow:
                return "The certificate has no validity period."
            case .privateKeyUnavailable:
                return "The private key for this certificate is not available on this device."
            case .privateKeyNotVerified:
                return "The private key was not proved to match this certificate."
            case .unsupportedKeyAlgorithm(let algorithm):
                return "The private key algorithm \(algorithm) is not supported."
            case .missingTeamIdentifier:
                return "The certificate names no team."
            case .purposeNotCodeSigning(let purpose):
                return "The certificate is for \(purpose), not app code signing."
            case .emptyCertificateChain:
                return "The certificate carries no chain."
            case .notAuthorizedByProfile(let uuid):
                return "The profile \(uuid) does not list this certificate."
            }
        }

        private static func day(_ date: Date) -> String {
            date.formatted(date: .abbreviated, time: .omitted)
        }
    }

    public struct Assessment: Equatable, Sendable {
        public let evidence: Evidence
        public let purpose: Purpose
        public let issues: [Issue]

        public var blockingIssues: [Issue] { issues.filter(\.isBlocking) }
        public var isUsable: Bool { blockingIssues.isEmpty }

        /// One sentence for the user, in the order the problems matter.
        public var summary: String {
            if isUsable {
                switch purpose {
                case .development: return "A development certificate that can sign for this team."
                case .distribution: return "A distribution certificate that can sign for this team."
                case .codeSigning, .unrecognized: return "A certificate that can sign for this team."
                case .notCodeSigning: return "A certificate that is not for app code signing."
                }
            }
            return blockingIssues.map(\.description).joined(separator: " ")
        }
    }

    // MARK: - Assessment

    public static func purpose(forCommonName name: String?) -> Purpose {
        guard let raw = name?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return .unrecognized
        }
        let prefixes: [(String, Purpose)] = [
            ("Apple Development:", .development),
            ("iPhone Developer:", .development),
            ("Mac Developer:", .development),
            ("Apple Distribution:", .distribution),
            ("iPhone Distribution:", .distribution),
            ("Developer ID Application:", .distribution),
            ("Pass Type ID:", .notCodeSigning("passes")),
            ("Website Push ID:", .notCodeSigning("website notifications")),
            ("Apple Push Services:", .notCodeSigning("push notifications")),
            ("Developer ID Installer:", .notCodeSigning("installer packages")),
        ]
        for (prefix, purpose) in prefixes where raw.hasPrefix(prefix) {
            return purpose
        }
        return .codeSigning
    }

    public static func assess(_ evidence: Evidence, now: Date = Date()) -> Assessment {
        var issues: [Issue] = []
        switch evidence.keyStatus {
        case .available:
            break
        case .unavailable:
            issues.append(.privateKeyUnavailable)
        case .unsupported:
            issues.append(.unsupportedKeyAlgorithm("this key type"))
        }
        if !evidence.keyPairVerified {
            issues.append(.privateKeyNotVerified)
        }
        if evidence.certificateChainByteCount == 0 {
            issues.append(.emptyCertificateChain)
        }
        if let notBefore = evidence.notBefore, let notAfter = evidence.notAfter {
            if now < notBefore { issues.append(.notYetValid(notBefore)) }
            if now >= notAfter { issues.append(.expired(notAfter)) }
        } else {
            issues.append(.notWithinAnyValidityWindow)
        }
        if (evidence.teamIdentifier ?? "").isEmpty {
            issues.append(.missingTeamIdentifier)
        }
        let purpose = Self.purpose(forCommonName: evidence.commonName)
        if case .notCodeSigning(let what) = purpose {
            issues.append(.purposeNotCodeSigning(what))
        }
        return Assessment(evidence: evidence, purpose: purpose, issues: issues)
    }

    /// Checks the profile's own list of authorized certificates.
    ///
    /// A profile lists the certificates it authorizes by their exact DER bytes; a
    /// certificate that is merely similar (same team, same name) is not authorized.
    public static func authorizationIssues(
        _ evidence: Evidence, in profile: ProvisioningProfile
    ) -> [Issue] {
        profile.developerCertificates.contains(evidence.certificateDER)
            ? []
            : [.notAuthorizedByProfile(profileUUID: profile.uuid)]
    }

    // MARK: - Inventory

    public struct Inventory: Sendable {
        public let assessments: [Assessment]

        /// Usable now, strongest purpose first. Kept in a fixed order so a choice between
        /// equally valid certificates does not depend on dictionary iteration.
        public var usable: [Assessment] {
            assessments.filter(\.isUsable).sorted { lhs, rhs in
                let lhsRank = Self.rank(lhs.purpose)
                let rhsRank = Self.rank(rhs.purpose)
                if lhsRank != rhsRank { return lhsRank < rhsRank }
                return (lhs.evidence.notAfter ?? .distantPast) > (rhs.evidence.notAfter ?? .distantPast)
            }
        }

        public var unusable: [Assessment] { assessments.filter { !$0.isUsable } }

        public func assessment(forCertificateDER der: Data) -> Assessment? {
            assessments.first { $0.evidence.certificateDER == der }
        }

        private static func rank(_ purpose: Purpose) -> Int {
            switch purpose {
            case .distribution: return 0
            case .development: return 1
            case .codeSigning: return 2
            case .unrecognized: return 3
            case .notCodeSigning: return 4
            }
        }

        public var summary: String {
            if assessments.isEmpty { return "No signing certificate is held." }
            if usable.isEmpty {
                return "No certificate can sign right now. "
                    + (unusable.first?.summary ?? "")
            }
            return usable.count == 1
                ? "One certificate can sign."
                : "\(usable.count) certificates can sign."
        }
    }

    public static func inventory(
        _ evidences: [Evidence], now: Date = Date()
    ) -> Inventory {
        Inventory(assessments: evidences.map { assess($0, now: now) })
    }
}
