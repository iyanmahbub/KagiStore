//
//  AccountSession.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// A signed-in Apple ID account session.
///
/// The session carries the teams and opaque provider token used by the
/// configured certificate-service abstraction. This is not Apple's GrandSlam
/// `adsid`, IDMS token, or Xcode developer token. The token is redacted by the
/// logger, and the password never enters this type.
public struct AccountSession: Codable, Hashable, Sendable {
    /// A development team the account belongs to.
    public struct Team: Codable, Hashable, Sendable {
        public let identifier: String
        public let name: String
        /// Free accounts can hold a limited number of App IDs.
        public let appIDLimit: Int?
        public let appIDUsed: Int?

        public init(
            identifier: String, name: String,
            appIDLimit: Int? = nil, appIDUsed: Int? = nil
        ) {
            self.identifier = identifier
            self.name = name
            self.appIDLimit = appIDLimit
            self.appIDUsed = appIDUsed
        }
    }

    /// The account's Apple ID email.
    public let appleIDEmail: String
    /// Teams the portal lists for this account.
    public let teams: [Team]
    /// Team the user selected for signing.
    public var preferredTeamIdentifier: String?
    /// Opaque token issued by the configured account/session provider and
    /// redacted in logs. It is not Apple's `adsid`, IDMS token, or Xcode
    /// developer token; never pass it to GrandSlam as Apple identity material.
    public let sessionToken: String
    public let issuedAt: Date
    /// Sessions are short-lived; the issuer says when.
    public let expiresAt: Date

    public init(
        appleIDEmail: String, teams: [Team],
        preferredTeamIdentifier: String? = nil,
        sessionToken: String, issuedAt: Date = Date(),
        expiresAt: Date
    ) {
        self.appleIDEmail = appleIDEmail
        self.teams = teams
        self.preferredTeamIdentifier = preferredTeamIdentifier ?? teams.first?.identifier
        self.sessionToken = sessionToken
        self.issuedAt = issuedAt
        self.expiresAt = expiresAt
    }

    /// The team signing should use.
    public var preferredTeam: Team? {
        if let preferredTeamIdentifier {
            return teams.first { $0.identifier == preferredTeamIdentifier }
        }
        return teams.first
    }

    public func isValid(now: Date = Date()) -> Bool {
        expiresAt > now
    }

    /// The address with most of the local part hidden, for list rows.
    public var displayEmail: String {
        guard let at = appleIDEmail.firstIndex(of: "@") else { return appleIDEmail }
        let local = appleIDEmail[..<at]
        let tail = appleIDEmail[at...]
        let hidden = String(repeating: "*", count: max(3, local.count - 2))
        return String(local.prefix(2)) + hidden + tail
    }

    /// Whether any team looks like a paid membership: free accounts
    /// report a ten-App-ID cap, paid ones report no cap at all.
    public var isPremiumAccount: Bool {
        teams.contains { team in
            guard let limit = team.appIDLimit else { return true }
            return limit > 10
        }
    }

    /// Display line for the certificates screen.
    public var displayLine: String {
        let email = StoreLog.maskedEmail(appleIDEmail)
        if let team = preferredTeam {
            return "\(email) · \(team.name)"
        }
        return email
    }
}

/// Supplies machine-identity headers for Apple ID authentication.
///
/// Apple's sign-in endpoints require device-identity data (anisette) with
/// every request. KagiStore fetches those headers from a server the user
/// configures — self-hosted or a service they trust — and never hardcodes a
/// third-party endpoint.
public protocol AnisetteProvider: Sendable {
    /// Returns the request headers to attach, for example the
    /// `X-Machine-*` family plus `X-Apple-Session-Token` helpers.
    func headers() async throws -> [String: String]
}

/// Anisette headers fetched from a configured HTTP endpoint.
public struct RemoteAnisetteProvider: AnisetteProvider {
    public enum AnisetteError: Error, Equatable {
        case notConfigured
        case badResponse(Int)
    }

    private let serverURL: URL?
    private let http: HTTPClient

    public init(serverURL: URL?, http: HTTPClient = URLSessionHTTPClient()) {
        self.serverURL = serverURL
        self.http = http
    }

    public func headers() async throws -> [String: String] {
        guard let serverURL else { throw AnisetteError.notConfigured }
        var request = URLRequest(url: serverURL.appendingPathComponent("headers"))
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await http.data(for: request)
        guard (200..<300).contains(response.statusCode) else {
            throw AnisetteError.badResponse(response.statusCode)
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: String] else {
            throw AnisetteError.badResponse(response.statusCode)
        }
        return object
    }
}

/// Anisette provider for environments without a configured server; every
/// call fails with guidance the settings screen can act on.
public struct UnconfiguredAnisetteProvider: AnisetteProvider {
    public init() {}
    public func headers() async throws -> [String: String] {
        throw RemoteAnisetteProvider.AnisetteError.notConfigured
    }
}
