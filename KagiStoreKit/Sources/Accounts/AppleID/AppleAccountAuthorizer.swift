//
//  AppleAccountAuthorizer.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Errors raised while authenticating an Apple ID.
public enum AccountError: Error, Equatable {
    case notConfigured
    case invalidCredentials
    case verificationCodeRequired
    case relayFailed(String)
    case sessionExpired
    case credentialRelayDisabled
}

/// Authenticates an Apple ID and returns a session for certificate work.
///
/// Account authorization is isolated behind this protocol. The production
/// relay implementation is disabled by default because it transmits Apple ID
/// credentials; a native Apple authentication implementation is required to
/// avoid that trust boundary. Users who prefer certificate-only signing never
/// touch this path.
public protocol AppleAccountAuthorizer: Sendable {
    func authorize(
        email: String, password: String,
        verificationCode: String?
    ) async throws -> AccountSession
    func refresh(_ session: AccountSession) async throws -> AccountSession
    func signOut(_ session: AccountSession) async throws
}

/// A legacy relay authorizer retained for migration/testing only.
///
/// Credential transmission requires explicit construction-time opt-in. The
/// app composition root does not opt in, so Apple ID passwords and 2FA codes
/// are not sent by the default account flow. This is not a substitute for a
/// native GrandSlam/SRP implementation.
public struct RelayAccountAuthorizer: AppleAccountAuthorizer {
    private let relayURL: URL?
    private let anisette: AnisetteProvider
    private let http: HTTPClient
    private let allowsCredentialTransmission: Bool

    public init(
        relayURL: URL?, anisette: AnisetteProvider,
        allowsCredentialTransmission: Bool = false,
        http: HTTPClient = URLSessionHTTPClient()
    ) {
        self.relayURL = relayURL
        self.anisette = anisette
        self.allowsCredentialTransmission = allowsCredentialTransmission
        self.http = http
    }

    public func authorize(
        email: String, password: String,
        verificationCode: String?
    ) async throws -> AccountSession {
        guard allowsCredentialTransmission else {
            throw AccountError.credentialRelayDisabled
        }
        guard let relayURL else { throw AccountError.notConfigured }

        var payload: [String: Any] = [
            "email": email,
            "password": password,
        ]
        if let verificationCode {
            payload["code"] = verificationCode
        }
        let body = try JSONSerialization.data(withJSONObject: payload)

        var request = URLRequest(url: relayURL.appendingPathComponent("authorize"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        for (name, value) in try await anisette.headers() {
            request.setValue(value, forHTTPHeaderField: name)
        }

        let (data, response) = try await http.data(for: request)
        switch response.statusCode {
        case 200:
            break
        case 401:
            throw AccountError.invalidCredentials
        case 412, 428:
            throw AccountError.verificationCodeRequired
        default:
            throw AccountError.relayFailed("HTTP \(response.statusCode)")
        }

        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let token = object["token"] as? String
        else {
            throw AccountError.relayFailed("malformed session response")
        }

        var teams: [AccountSession.Team] = []
        if let rawTeams = object["teams"] as? [[String: Any]] {
            teams = rawTeams.compactMap { entry in
                guard let identifier = entry["identifier"] as? String else { return nil }
                return AccountSession.Team(
                    identifier: identifier,
                    name: entry["name"] as? String ?? identifier,
                    appIDLimit: entry["appIDLimit"] as? Int,
                    appIDUsed: entry["appIDUsed"] as? Int)
            }
        }

        let expiresAt =
            (object["expiresIn"] as? TimeInterval)
            .map { Date().addingTimeInterval($0) }
            ?? Date().addingTimeInterval(3600)

        return AccountSession(
            appleIDEmail: email, teams: teams,
            sessionToken: token, expiresAt: expiresAt)
    }

    public func refresh(_ session: AccountSession) async throws -> AccountSession {
        guard allowsCredentialTransmission else {
            throw AccountError.credentialRelayDisabled
        }
        guard let relayURL else { throw AccountError.notConfigured }
        guard session.isValid() else { throw AccountError.sessionExpired }

        var request = URLRequest(url: relayURL.appendingPathComponent("refresh"))
        request.httpMethod = "POST"
        request.setValue(
            "Bearer \(session.sessionToken)",
            forHTTPHeaderField: "Authorization")
        for (name, value) in try await anisette.headers() {
            request.setValue(value, forHTTPHeaderField: name)
        }

        let (data, response) = try await http.data(for: request)
        guard (200..<300).contains(response.statusCode) else {
            throw AccountError.sessionExpired
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let token = object["token"] as? String
        else {
            throw AccountError.relayFailed("malformed refresh response")
        }
        let expiresAt =
            (object["expiresIn"] as? TimeInterval)
            .map { Date().addingTimeInterval($0) }
            ?? Date().addingTimeInterval(3600)
        return AccountSession(
            appleIDEmail: session.appleIDEmail,
            teams: session.teams,
            preferredTeamIdentifier: session.preferredTeamIdentifier,
            sessionToken: token,
            issuedAt: Date(), expiresAt: expiresAt)
    }

    public func signOut(_ session: AccountSession) async throws {
        guard allowsCredentialTransmission else {
            throw AccountError.credentialRelayDisabled
        }
        guard let relayURL else { return }
        var request = URLRequest(url: relayURL.appendingPathComponent("signout"))
        request.httpMethod = "POST"
        request.setValue(
            "Bearer \(session.sessionToken)",
            forHTTPHeaderField: "Authorization")
        _ = try? await http.data(for: request)
    }
}
