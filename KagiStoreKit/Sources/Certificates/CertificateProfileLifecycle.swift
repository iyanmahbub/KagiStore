//
//  CertificateProfileLifecycle.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import CryptoKit
import Foundation

/// Live, non-persisted lifecycle assessments for imported certificates and
/// provisioning profiles. Authorization facts are always recomputed from the
/// current Keychain-backed identity and parsed profile values.
public enum CertificateProfileLifecycle {
    public enum CertificateStatus: String, CaseIterable, Sendable {
        case usable
        case expiringWithin7Days
        case expiringWithin30Days
        case expiringWithin90Days
        case expired
        case notYetValid
        case invalid
        case missingPrivateKey
        case unsupportedKey
        case revocationUnknown
        case revoked

        public var title: String {
            switch self {
            case .usable: "Usable"
            case .expiringWithin7Days: "Expires within 7 days"
            case .expiringWithin30Days: "Expires within 30 days"
            case .expiringWithin90Days: "Expires within 90 days"
            case .expired: "Expired"
            case .notYetValid: "Not yet valid"
            case .invalid: "Invalid certificate data"
            case .missingPrivateKey: "Private key unavailable"
            case .unsupportedKey: "Unsupported key"
            case .revocationUnknown: "Revocation not verified"
            case .revoked: "Revoked (verified OCSP)"
            }
        }

        public var isUsable: Bool {
            switch self {
            case .usable, .expiringWithin7Days, .expiringWithin30Days,
                .expiringWithin90Days:
                true
            case .expired, .notYetValid, .invalid, .missingPrivateKey,
                .unsupportedKey, .revocationUnknown, .revoked:
                false
            }
        }
    }

    public enum ProfileStatus: String, CaseIterable, Sendable {
        case usable
        case expiringWithin7Days
        case expiringWithin30Days
        case expiringWithin90Days
        case expired
        case notYetValid
        case invalid
        case unverified
        case unsupported

        public var title: String {
            switch self {
            case .usable: "Verified and usable"
            case .expiringWithin7Days: "Expires within 7 days"
            case .expiringWithin30Days: "Expires within 30 days"
            case .expiringWithin90Days: "Expires within 90 days"
            case .expired: "Expired"
            case .notYetValid: "Not yet valid"
            case .invalid: "Invalid profile validity dates"
            case .unverified: "Unverified — cannot authorize"
            case .unsupported: "Unsupported platform"
            }
        }

        public var isUsable: Bool {
            switch self {
            case .usable, .expiringWithin7Days, .expiringWithin30Days,
                .expiringWithin90Days:
                true
            case .expired, .notYetValid, .invalid, .unverified, .unsupported:
                false
            }
        }
    }

    public enum Relationship: String, Sendable {
        case authorized
        case unverifiedProfile
        case certificateNotAuthorized
        case teamMismatch
        case bundleMismatch
        case profileExpired
        case profileNotYetValid
        case profileInvalid
        case profileUnsupported
        case certificateUnavailable

        public var title: String {
            switch self {
            case .authorized: "Verified certificate and team match (not install authorization)"
            case .unverifiedProfile: "Profile is unverified; no authorization"
            case .certificateNotAuthorized: "Certificate fingerprint not authorized"
            case .teamMismatch: "Team identifier mismatch"
            case .bundleMismatch: "Bundle identifier not covered"
            case .profileExpired: "Profile expired"
            case .profileNotYetValid: "Profile not yet valid"
            case .profileInvalid: "Profile validity dates conflict"
            case .profileUnsupported: "Profile platform is unsupported"
            case .certificateUnavailable: "Certificate is not currently usable"
            }
        }
    }

    public enum ExpiryForecast: String, CaseIterable, Sendable {
        case expired
        case within7Days
        case within30Days
        case within90Days
        case beyond90Days

        public var title: String {
            switch self {
            case .expired: "Expired"
            case .within7Days: "Within 7 days"
            case .within30Days: "Within 30 days"
            case .within90Days: "Within 90 days"
            case .beyond90Days: "Beyond 90 days"
            }
        }
    }

    /// Safe view of the public certificate facts needed by forecasts and
    /// relationships. No key handle, PKCS#12 bytes, password, or account
    /// credential is retained here.
    public struct IdentityEvidence: Sendable, Equatable {
        public let fingerprint: String
        public let teamIdentifier: String?
        public let notBefore: Date?
        public let notAfter: Date?
        public let keyStatus: PKCS12Identity.SigningKeyStatus
        public let certificateKeyMatchVerified: Bool

        public init(
            fingerprint: String,
            teamIdentifier: String?,
            notBefore: Date?,
            notAfter: Date?,
            keyStatus: PKCS12Identity.SigningKeyStatus,
            certificateKeyMatchVerified: Bool
        ) {
            self.fingerprint = fingerprint.lowercased()
            self.teamIdentifier = teamIdentifier
            self.notBefore = notBefore
            self.notAfter = notAfter
            self.keyStatus = keyStatus
            self.certificateKeyMatchVerified = certificateKeyMatchVerified
        }

        public init(identity: PKCS12Identity) {
            self.init(
                fingerprint: identity.stableReference,
                teamIdentifier: identity.teamIdentifier,
                notBefore: identity.notBefore,
                notAfter: identity.notAfter,
                keyStatus: identity.signingKeyStatus,
                certificateKeyMatchVerified: identity.certificateKeyMatchVerified)
        }
    }

    /// Status based on absolute instants (not local calendar days), so DST and
    /// timezone changes cannot move validity boundaries.
    public static func certificateStatus(
        _ identity: IdentityEvidence,
        revocation: RevocationStatus? = nil,
        certificateDER: Data? = nil,
        now: Date = Date()
    ) -> CertificateStatus {
        guard identity.certificateKeyMatchVerified,
            let notBefore = identity.notBefore,
            let notAfter = identity.notAfter,
            notBefore < notAfter
        else { return .invalid }
        if notBefore > now { return .notYetValid }
        if notAfter <= now { return .expired }
        if let certificateDER,
            revocation?.isFreshVerifiedRevoked(for: certificateDER, now: now) == true
        {
            return .revoked
        }
        switch identity.keyStatus {
        case .unavailable: return .missingPrivateKey
        case .unsupported: return .unsupportedKey
        case .available: break
        }
        guard let certificateDER,
            revocation?.isFreshVerifiedGood(for: certificateDER, now: now) == true
        else { return .revocationUnknown }
        return forecastStatus(expiration: notAfter, now: now)
    }

    public static func profileStatus(
        _ profile: ProvisioningProfile,
        now: Date = Date()
    ) -> ProfileStatus {
        guard profile.signatureVerified else { return .unverified }
        let platforms = profile.entitlements["platforms"] as? [String]
        if let platforms, !platforms.isEmpty,
            !platforms.contains(where: { $0.caseInsensitiveCompare("iOS") == .orderedSame })
        {
            return .unsupported
        }
        if let creationDate = profile.creationDate, creationDate > profile.expirationDate {
            return .invalid
        }
        if let creationDate = profile.creationDate, creationDate > now {
            return .notYetValid
        }
        guard profile.expirationDate > now else { return .expired }
        return forecastStatus(expiration: profile.expirationDate, now: now)
    }

    /// An exact, read-only relationship. This mirrors the production facts
    /// (CMS trust, DeveloperCertificates membership, team and App ID coverage)
    /// but does not replace SigningEligibility's full per-run authorization.
    public static func relationship(
        identity: IdentityEvidence,
        profile: ProvisioningProfile,
        bundleIdentifier: String? = nil,
        revocation: RevocationStatus? = nil,
        certificateDER: Data? = nil,
        now: Date = Date()
    ) -> Relationship {
        guard profile.signatureVerified else { return .unverifiedProfile }
        let authorizedFingerprints = Set(profile.developerCertificates.map(fingerprint))
        guard authorizedFingerprints.contains(identity.fingerprint) else {
            return .certificateNotAuthorized
        }
        guard let team = identity.teamIdentifier, profile.matches(teamIdentifier: team) else {
            return .teamMismatch
        }
        if let bundleIdentifier, !profile.covers(bundleIdentifier: bundleIdentifier) {
            return .bundleMismatch
        }
        switch profileStatus(profile, now: now) {
        case .expired: return .profileExpired
        case .notYetValid: return .profileNotYetValid
        case .invalid: return .profileInvalid
        case .unverified: return .unverifiedProfile
        case .unsupported: return .profileUnsupported
        case .usable, .expiringWithin7Days, .expiringWithin30Days,
            .expiringWithin90Days:
            break
        }
        guard certificateStatus(
            identity, revocation: revocation, certificateDER: certificateDER, now: now).isUsable
        else {
            return .certificateUnavailable
        }
        return .authorized
    }

    public static func deviceScope(of profile: ProvisioningProfile) -> String {
        if profile.provisionsAllDevices { return "All devices" }
        if let devices = profile.provisionedDevices {
            return "Registered devices (\(devices.count))"
        }
        return "No device list"
    }

    public static func distributionType(of profile: ProvisioningProfile) -> String {
        if profile.entitlements["get-task-allow"] as? Bool == true {
            return "Development"
        }
        if profile.provisionsAllDevices { return "Enterprise / all devices" }
        if profile.provisionedDevices != nil { return "Ad Hoc" }
        return "App Store / distribution"
    }

    public static func fingerprint(_ certificateDER: Data) -> String {
        SHA256.hash(data: certificateDER).map { String(format: "%02x", $0) }.joined()
    }

    /// Expiration impact for a saved per-bundle identity preference. Equality
    /// is exact against the stable SHA-256 certificate reference; display
    /// names are deliberately never used as a relationship key.
    public static func configuredBundles(
        referencing fingerprint: String,
        referencesByBundleIdentifier: [String: String]
    ) -> [String] {
        let normalized = fingerprint.lowercased()
        guard normalized.count == 64,
            normalized.utf8.allSatisfy({
                (48...57).contains($0) || (97...102).contains($0)
            })
        else { return [] }
        return referencesByBundleIdentifier.compactMap { bundleIdentifier, reference in
            reference.caseInsensitiveCompare(normalized) == .orderedSame
                ? bundleIdentifier : nil
        }.sorted()
    }

    /// Remaining complete 24-hour periods, independent of the current
    /// timezone and daylight-saving calendar. Expired dates return zero.
    public static func remainingWholeDays(
        until expiration: Date,
        now: Date = Date()
    ) -> Int {
        guard expiration > now else { return 0 }
        return Int(expiration.timeIntervalSince(now) / (24 * 60 * 60))
    }

    public static func expiryForecast(
        expiration: Date,
        now: Date = Date()
    ) -> ExpiryForecast {
        if expiration <= now { return .expired }
        let seconds = expiration.timeIntervalSince(now)
        if seconds <= 7 * 24 * 60 * 60 { return .within7Days }
        if seconds <= 30 * 24 * 60 * 60 { return .within30Days }
        if seconds <= 90 * 24 * 60 * 60 { return .within90Days }
        return .beyond90Days
    }

    private static func forecastStatus(expiration: Date, now: Date) -> CertificateStatus {
        switch expiryForecast(expiration: expiration, now: now) {
        case .expired: .expired
        case .within7Days: .expiringWithin7Days
        case .within30Days: .expiringWithin30Days
        case .within90Days: .expiringWithin90Days
        case .beyond90Days: .usable
        }
    }

    private static func forecastStatus(expiration: Date, now: Date) -> ProfileStatus {
        switch expiryForecast(expiration: expiration, now: now) {
        case .expired: .expired
        case .within7Days: .expiringWithin7Days
        case .within30Days: .expiringWithin30Days
        case .within90Days: .expiringWithin90Days
        case .beyond90Days: .usable
        }
    }
}
