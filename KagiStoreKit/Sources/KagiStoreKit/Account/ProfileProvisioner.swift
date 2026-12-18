import Foundation

/// Obtains provisioning profiles for the apps KagiStore signs.
///
/// Profile provisioning is the counterpart of certificate issuance: given a
/// session and an App ID request, the portal returns a profile document.
/// KagiStore also supports importing profiles the user already has, which
/// is the common path for certificate-only setups.
public enum ProfileProvisioner {
    public enum ProvisionError: Error, Equatable {
        case notConfigured
        case portalFailed(String)
        case badResponse
    }

    /// A request for a profile covering one bundle identifier.
    public struct ProfileRequest: Sendable, Equatable {
        public let bundleIdentifier: String
        public let displayName: String
        /// Explicit devices for development profiles; empty means the
        /// portal's default set.
        public let deviceUDIDs: [String]
        /// Use a wildcard App ID (`TEAM.*`) when the account has quota.
        public let wildcard: Bool

        public init(bundleIdentifier: String, displayName: String,
                    deviceUDIDs: [String] = [], wildcard: Bool = false) {
            self.bundleIdentifier = bundleIdentifier
            self.displayName = displayName
            self.deviceUDIDs = deviceUDIDs
            self.wildcard = wildcard
        }
    }

    /// Asks the configured portal for a profile covering the request.
    public static func request(_ request: ProfileRequest,
                               session: AccountSession,
                               portalURL: URL,
                               http: HTTPClient = URLSessionHTTPClient()) async throws -> ProvisioningProfile {
        var urlRequest = URLRequest(url: portalURL.appendingPathComponent("profiles"))
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.setValue("Bearer \(session.sessionToken)",
                            forHTTPHeaderField: "Authorization")

        let payload: [String: Any] = [
            "bundleIdentifier": request.bundleIdentifier,
            "displayName": request.displayName,
            "devices": request.deviceUDIDs,
            "wildcard": request.wildcard,
            "teamIdentifier": session.preferredTeam?.identifier ?? "",
        ]
        urlRequest.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await http.data(for: urlRequest)
        guard (200..<300).contains(response.statusCode) else {
            throw ProvisionError.portalFailed("HTTP \(response.statusCode)")
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let profileBase64 = object["profile"] as? String,
              let profileData = Data(base64Encoded: profileBase64) else {
            throw ProvisionError.badResponse
        }
        return try ProvisioningProfile.parse(profileData)
    }

    /// Imports a profile the user picked from Files.
    public static func `import`(contentsOf url: URL) throws -> ProvisioningProfile {
        try ProvisioningProfile.parse(Data(contentsOf: url))
    }

    /// Picks the best profile for a bundle identifier from a collection:
    /// an exact, unexpired match first, then a wildcard, preferring the
    /// one that expires soonest among equals so short-lived free-account
    /// profiles are not wasted.
    public static func bestMatch(in profiles: [ProvisioningProfile],
                                 for bundleIdentifier: String,
                                 now: Date = Date()) -> ProvisioningProfile? {
        let valid = profiles.filter { $0.isValid(now: now) }
        let exact = valid.filter { $0.applicationIdentifier?.hasSuffix(".\(bundleIdentifier)") == true }
            .sorted { $0.expirationDate < $1.expirationDate }
        if let match = exact.first {
            return match
        }
        let wildcard = valid.filter {
            guard let identifier = $0.applicationIdentifier else { return false }
            return identifier.hasSuffix(".*")
        }.sorted { $0.expirationDate < $1.expirationDate }
        return wildcard.first
    }
}
