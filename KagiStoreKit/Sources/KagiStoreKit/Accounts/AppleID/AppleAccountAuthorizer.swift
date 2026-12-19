import Foundation

/// Errors raised while authenticating an Apple ID.
public enum AccountError: Error, Equatable {
    case notConfigured
    case invalidCredentials
    case verificationCodeRequired
    case relayFailed(String)
    case sessionExpired
}

/// Authenticates an Apple ID and returns a session for certificate work.
///
/// The exchange itself — the challenge-response protocol Apple's sign-in
/// uses — runs against a user-configured account relay together with the
/// anisette headers from `AnisetteProvider`. Keeping the protocol behind
/// this interface means the certificate pipeline never cares how the
/// session was obtained, and users who prefer certificate-only signing
/// never touch this path at all.
public protocol AppleAccountAuthorizer: Sendable {
    func authorize(email: String, password: String,
                   verificationCode: String?) async throws -> AccountSession
    func refresh(_ session: AccountSession) async throws -> AccountSession
    func signOut(_ session: AccountSession) async throws
}

/// The relay-backed authorizer used in production.
///
/// KagiStore posts `{email, password, code}` plus the anisette headers to
/// the relay the user configured in Settings. Credentials go to that
/// endpoint and nowhere else; the response is a JSON session the app keeps
/// in memory only.
public struct RelayAccountAuthorizer: AppleAccountAuthorizer {
    private let relayURL: URL?
    private let anisette: AnisetteProvider
    private let http: HTTPClient

    public init(relayURL: URL?, anisette: AnisetteProvider,
                http: HTTPClient = URLSessionHTTPClient()) {
        self.relayURL = relayURL
        self.anisette = anisette
        self.http = http
    }

    public func authorize(email: String, password: String,
                          verificationCode: String?) async throws -> AccountSession {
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
              let token = object["token"] as? String else {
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

        let expiresAt = (object["expiresIn"] as? TimeInterval)
            .map { Date().addingTimeInterval($0) }
            ?? Date().addingTimeInterval(3600)

        return AccountSession(appleIDEmail: email, teams: teams,
                              sessionToken: token, expiresAt: expiresAt)
    }

    public func refresh(_ session: AccountSession) async throws -> AccountSession {
        guard let relayURL else { throw AccountError.notConfigured }
        guard session.isValid() else { throw AccountError.sessionExpired }

        var request = URLRequest(url: relayURL.appendingPathComponent("refresh"))
        request.httpMethod = "POST"
        request.setValue("Bearer \(session.sessionToken)",
                         forHTTPHeaderField: "Authorization")
        for (name, value) in try await anisette.headers() {
            request.setValue(value, forHTTPHeaderField: name)
        }

        let (data, response) = try await http.data(for: request)
        guard (200..<300).contains(response.statusCode) else {
            throw AccountError.sessionExpired
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = object["token"] as? String else {
            throw AccountError.relayFailed("malformed refresh response")
        }
        let expiresAt = (object["expiresIn"] as? TimeInterval)
            .map { Date().addingTimeInterval($0) }
            ?? Date().addingTimeInterval(3600)
        return AccountSession(appleIDEmail: session.appleIDEmail,
                              teams: session.teams,
                              preferredTeamIdentifier: session.preferredTeamIdentifier,
                              sessionToken: token,
                              issuedAt: Date(), expiresAt: expiresAt)
    }

    public func signOut(_ session: AccountSession) async throws {
        guard let relayURL else { return }
        var request = URLRequest(url: relayURL.appendingPathComponent("signout"))
        request.httpMethod = "POST"
        request.setValue("Bearer \(session.sessionToken)",
                         forHTTPHeaderField: "Authorization")
        _ = try? await http.data(for: request)
    }
}
