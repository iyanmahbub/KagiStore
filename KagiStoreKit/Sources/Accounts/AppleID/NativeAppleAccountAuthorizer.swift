//
//  NativeAppleAccountAuthorizer.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Apple account identity returned by the GrandSlam session payload. This is
/// intentionally not `AccountSession.sessionToken` and cannot be used as one.
public struct AppleIDAccountIdentifier: Codable, Equatable, Hashable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let adsid: String

    public init(adsid: String) throws {
        guard Self.isSafeIdentifier(adsid) else {
            throw AppleIDServiceError.invalidInput("Apple account identifier was invalid.")
        }
        self.adsid = adsid
    }

    public var description: String { "AppleIDAccountIdentifier([redacted])" }
    public var debugDescription: String { description }

    private static func isSafeIdentifier(_ value: String) -> Bool {
        !value.isEmpty
            && value.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil
    }
}

/// A Developer Program team identifier supplied by the account owner or
/// recovered from an imported signing artifact. Apple team IDs are ten
/// uppercase ASCII letters/digits; this type rejects anything else before it
/// reaches a portal request or the Keychain.
public struct AppleDeveloperTeamIdentifier: Equatable, Hashable, Sendable, CustomStringConvertible {
    public let rawValue: String

    public init(_ value: String) throws {
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard normalized.count == 10,
            normalized.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) })
        else {
            throw AppleIDServiceError.invalidInput(
                "Enter a valid 10-character Apple Developer Team ID.")
        }
        rawValue = normalized
    }

    public var description: String { rawValue }
}

/// Short-lived GrandSlam identity material. Keep distinct from relay-backed
/// `AccountSession`; never persist or log these values through that model.
public struct AppleIDGrandSlamCredentials: Codable, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let accountIdentifier: AppleIDAccountIdentifier
    public let idmsToken: String
    public let sessionKey: Data
    public let sessionCookie: Data

    public init(
        accountIdentifier: AppleIDAccountIdentifier,
        idmsToken: String,
        sessionKey: Data,
        sessionCookie: Data
    ) throws {
        guard !idmsToken.isEmpty,
            idmsToken.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil,
            sessionKey.count == 32,
            !sessionCookie.isEmpty
        else {
            throw AppleIDServiceError.invalidInput("Apple GrandSlam session material was incomplete.")
        }
        self.accountIdentifier = accountIdentifier
        self.idmsToken = idmsToken
        self.sessionKey = sessionKey
        self.sessionCookie = sessionCookie
    }

    public var description: String { "AppleIDGrandSlamCredentials([redacted])" }
    public var debugDescription: String { description }
}

/// Apple developer-portal credentials are kept in their own type. There is no
/// initializer or conversion from `AccountSession.sessionToken`.
public struct AppleDeveloperPortalCredentials: Codable, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let accountIdentifier: AppleIDAccountIdentifier
    public let developerToken: String
    /// JWT expiry, when the token itself carries a parseable exp claim.
    public let expiresAt: Date?
    /// Apple app-token response metadata. Apple has returned expiry in both
    /// seconds and milliseconds; duration is the fallback when expiry is absent.
    /// Optional fields preserve decoding of sessions saved by earlier builds.
    public let appleExpiry: UInt64?
    public let duration: UInt64?
    public let savedAt: Date?

    /// Resolves Apple's stated expiry first, then its duration from the time the
    /// token was saved. If Apple supplied neither, the token is tried until the
    /// Developer Portal explicitly refuses it, as in the source session flows.
    public var effectiveExpiry: Date? {
        if let appleExpiry {
            if appleExpiry >= 100_000_000_000 {
                return Date(timeIntervalSince1970: TimeInterval(appleExpiry / 1000))
            }
            if appleExpiry >= 1_000_000_000 {
                return Date(timeIntervalSince1970: TimeInterval(appleExpiry))
            }
        }
        if let duration, duration > 0, let savedAt {
            return savedAt.addingTimeInterval(TimeInterval(duration))
        }
        return expiresAt
    }

    public func isExpired(at date: Date = .now, margin: TimeInterval = 0) -> Bool {
        guard let expiry = effectiveExpiry else { return false }
        return expiry.timeIntervalSince(date) <= margin
    }

    public init(
        accountIdentifier: AppleIDAccountIdentifier,
        developerToken: String,
        expiresAt: Date? = nil,
        appleExpiry: UInt64? = nil,
        duration: UInt64? = nil,
        savedAt: Date? = .now
    ) throws {
        guard !developerToken.isEmpty,
            developerToken.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil
        else {
            throw AppleIDServiceError.invalidInput("Apple developer token was invalid.")
        }
        self.accountIdentifier = accountIdentifier
        self.developerToken = developerToken
        self.expiresAt = expiresAt
        self.appleExpiry = appleExpiry
        self.duration = duration
        self.savedAt = savedAt
    }

    public var description: String { "AppleDeveloperPortalCredentials([redacted])" }
    public var debugDescription: String { description }
}

/// A persisted native Apple session. It is encoded only by
/// `AppleIDSessionVault` into the device Keychain and has no conversion to the
/// relay/provider `AccountSession` type.
public struct AppleIDNativeSession: Codable, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let email: String
    public let grandSlamCredentials: AppleIDGrandSlamCredentials
    public let portalCredentials: AppleDeveloperPortalCredentials
    public let serviceURL: URL
    /// The Anisette identity endpoint used at sign-in. Optional for sessions
    /// created by older app versions; never inferred from the GrandSlam URL.
    public let anisetteServerURL: URL?
    public let sessionHeaders: [String: String]
    public let updatedAt: Date

    public init(
        email: String, grandSlamCredentials: AppleIDGrandSlamCredentials,
        portalCredentials: AppleDeveloperPortalCredentials, serviceURL: URL,
        anisetteServerURL: URL? = nil,
        sessionHeaders: [String: String], updatedAt: Date = .now
    ) throws {
        guard email.contains("@"),
            portalCredentials.accountIdentifier == grandSlamCredentials.accountIdentifier,
            AnisetteGenerator.secureHTTPSURL(serviceURL.absoluteString) != nil,
            anisetteServerURL.map({ AnisetteServerURL.validatedServerURL($0.absoluteString) != nil }) ?? true
        else {
            throw AppleIDServiceError.invalidInput("Apple session identity or service endpoint was invalid.")
        }
        self.email = email
        self.grandSlamCredentials = grandSlamCredentials
        self.portalCredentials = portalCredentials
        self.serviceURL = serviceURL
        self.anisetteServerURL = anisetteServerURL
        self.sessionHeaders = AppleGrandSlamResponse.sessionHeadersOnly(from: sessionHeaders)
        self.updatedAt = updatedAt
    }

    public var description: String { "AppleIDNativeSession([redacted])" }
    public var debugDescription: String { description }
}

/// The minimum native sign-in boundary. Implementations must keep Apple
/// GrandSlam credentials and portal tokens separate from relay `AccountSession`
/// records. It is deliberately not conformed to by `RelayAccountAuthorizer`.
public protocol NativeAppleAccountAuthorizing: Sendable {
    /// Capabilities must describe implemented behavior, not configured URLs.
    var capabilities: NativeAppleAccountCapabilities { get }

    func beginSignIn(
        email: String,
        password: String,
        serviceURL: URL,
        anisette: AnisetteHeaderBundle
    ) async throws -> NativeAppleAccountAuthorization

    func submitVerificationCode(
        _ code: String,
        for challenge: NativeAppleTwoFactorChallenge
    ) async throws -> NativeAppleAccountAuthorization

    /// Drops transient credentials and session headers for an abandoned challenge.
    func cancelVerification(for challenge: NativeAppleTwoFactorChallenge) async
}

/// Session lifecycle operations are deliberately separate from relay
/// `AppleAccountAuthorizer` refresh and sign-out operations.
public protocol NativeAppleAccountSessionManaging: Sendable {
    /// Refreshes the Developer Portal app token while saved GrandSlam
    /// credentials remain valid. It does not renew an expired Apple Account
    /// session; that still requires interactive sign-in.
    func refreshSession(
        _ session: AppleIDNativeSession,
        anisette: AnisetteHeaderBundle
    ) async throws -> AppleIDNativeSession
    /// Removes native credentials from this device's Keychain only.
    func removeSessionLocally(_ session: AppleIDNativeSession) async throws
    /// No remote endpoint is contacted unless Apple publishes a supported contract.
    func revokeSessionRemotely(_ session: AppleIDNativeSession) async throws
}

/// Explicit implemented milestones required before the sign-in UI can enable
/// submission. Capabilities are supplied by the concrete native authorizer,
/// not inferred from endpoint configuration.
public struct NativeAppleAccountCapabilities: OptionSet, Equatable, Sendable {
    public let rawValue: UInt16

    public init(rawValue: UInt16) { self.rawValue = rawValue }

    public static let grandSlamSRP = Self(rawValue: 1 << 0)
    public static let authenticatedSessionMaterial = Self(rawValue: 1 << 1)
    public static let twoFactorExecution = Self(rawValue: 1 << 2)
    public static let developerPortalToken = Self(rawValue: 1 << 3)
    public static let secureAppleCredentialStorage = Self(rawValue: 1 << 4)
    public static let accountStoreIntegration = Self(rawValue: 1 << 5)

    public static let requiredForSignIn: Self = [
        .grandSlamSRP,
        .authenticatedSessionMaterial,
        .twoFactorExecution,
        .developerPortalToken,
        .secureAppleCredentialStorage,
        .accountStoreIntegration,
    ]

    public var supportsCompleteSignIn: Bool {
        isSuperset(of: .requiredForSignIn)
    }
}

/// Bounds the lifetime and number of in-memory challenges. A pending 2FA
/// exchange retains a password only until the user completes or abandons it.
enum AppleIDTwoFactorChallengePolicy {
    static let lifetime: TimeInterval = 5 * 60
    static let maximumPendingCount = 4

    static func isExpired(createdAt: Date, now: Date) -> Bool {
        now.timeIntervalSince(createdAt) >= lifetime
    }
}

/// A native authorization result is deliberately separate from `AccountSession`.
public enum NativeAppleAccountAuthorization: Sendable {
    case verificationRequired(NativeAppleTwoFactorChallenge)
    case authorized(AppleIDNativeSession)
}

/// A trusted phone destination advertised by Apple's two-factor endpoint.
public struct AppleIDTrustedPhoneNumber: Equatable, Sendable, Identifiable {
    public let id: Int
    public let numberWithDialCode: String

    public init(id: Int, numberWithDialCode: String) {
        self.id = id
        self.numberWithDialCode = numberWithDialCode
    }
}

/// In-memory challenge context. Apple identifiers and session headers are
/// scoped to the challenge and are never converted into relay account fields.
public struct NativeAppleTwoFactorChallenge: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let id: UUID
    public let email: String
    public let delivery: AppleIDTwoFactorDelivery
    public let serviceURL: URL
    public let urlBag: [String: String]
    public let anisette: AnisetteHeaderBundle
    public let sessionHeaders: [String: String]
    public let trustedPhoneNumbers: [AppleIDTrustedPhoneNumber]
    public let selectedPhoneNumberID: Int?
    let credentials: AppleIDGrandSlamCredentials

    public init(
        id: UUID = UUID(),
        email: String,
        delivery: AppleIDTwoFactorDelivery,
        serviceURL: URL,
        urlBag: [String: String],
        anisette: AnisetteHeaderBundle,
        sessionHeaders: [String: String],
        credentials: AppleIDGrandSlamCredentials,
        trustedPhoneNumbers: [AppleIDTrustedPhoneNumber] = [],
        selectedPhoneNumberID: Int? = nil
    ) {
        self.id = id
        self.email = email
        self.delivery = delivery
        self.serviceURL = serviceURL
        self.urlBag = urlBag
        self.anisette = anisette
        self.sessionHeaders = AppleGrandSlamResponse.sessionHeadersOnly(from: sessionHeaders)
        self.trustedPhoneNumbers = trustedPhoneNumbers
        self.selectedPhoneNumberID = selectedPhoneNumberID
        self.credentials = credentials
    }

    /// Produce the existing challenge request plan with the separately typed
    /// Apple `adsid` and IDMS token. This does not send requests or own retries.
    public func requestPlan(phoneNumberID: Int? = nil) throws -> AppleIDTwoFactorChallengePlan {
        try AppleIDTwoFactorChallenge.plan(
            delivery: delivery,
            urlBag: urlBag,
            adsid: credentials.accountIdentifier.adsid,
            idmsToken: credentials.idmsToken,
            anisette: anisette,
            sessionHeaders: sessionHeaders,
            phoneNumberID: phoneNumberID ?? selectedPhoneNumberID ?? 1)
    }

    public var description: String { "NativeAppleTwoFactorChallenge([redacted])" }
    public var debugDescription: String { description }

    public func verificationRequest(
        code: String, verificationURL: URL,
        sessionHeaders: [String: String]? = nil
    ) throws -> URLRequest {
        try AppleIDTwoFactorChallenge.verificationRequest(
            delivery: delivery,
            code: code,
            adsid: credentials.accountIdentifier.adsid,
            idmsToken: credentials.idmsToken,
            verificationURL: verificationURL,
            anisette: anisette,
            sessionHeaders: sessionHeaders ?? self.sessionHeaders,
            phoneNumberID: selectedPhoneNumberID ?? 1)
    }
}
