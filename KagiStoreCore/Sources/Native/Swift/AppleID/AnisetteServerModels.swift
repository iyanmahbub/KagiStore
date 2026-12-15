// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation

/// Modular Anisette v3 machine-identity generation shared by every Free Apple ID flow.
///
/// The generator owns the machine `identifier`, the provisioned `adi_pb` state, and the
/// per-request one-time password derived from those values, so `AppleIDSigningService`
/// only has to attach the resulting headers to Apple requests.
public enum AnisetteServerCatalog {
    /// The server selected when a user has not configured a custom endpoint.
    public static let defaultURLString = "https://ani.iloader.app"
    public static let jkcoxsonURLString = "https://mac-ani.jkcoxson.com"
    public static let sideStoreURLString = "https://new.ani.sidestore.io"

    /// Rewrites legacy built-in endpoint hosts while preserving any endpoint path or port.
    public static func migratedEndpoint(_ value: String) -> String {
        guard let url = validatedServerURL(value),
              let host = url.host?.lowercased(),
              let replacement = legacyHostMigrations[host],
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return value
        }
        components.host = replacement
        return components.url?.absoluteString ?? value
    }

    private static let legacyHostMigrations = [
        "iloader.app": "ani.iloader.app",
        "jkcoxson.com": "mac-ani.jkcoxson.com",
        "sidestore.io": "new.ani.sidestore.io"
    ]

    /// Known endpoints offered in the account sign-in flow.
    public static let serverURLStrings = [
        defaultURLString,
        jkcoxsonURLString,
        sideStoreURLString
    ]

    /// Ordered concrete endpoints for Auto. A configured custom URL remains a single candidate.
    public static func candidateURLs(forSelection selection: String?) -> [URL] {
        let value = selection?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return switch value.lowercased() {
        case "", "auto", "default": serverURLStrings.compactMap(validatedServerURL)
        case "iloader": [URL(string: defaultURLString)].compactMap { $0 }
        case "jkcoxson": [URL(string: jkcoxsonURLString)].compactMap { $0 }
        case "sidestore": [URL(string: sideStoreURLString)].compactMap { $0 }
        default: validatedServerURL(migratedEndpoint(value)).map { [$0] } ?? []
        }
    }

    public static func resolvedURL(forSelection selection: String?) -> URL? {
        candidateURLs(forSelection: selection).first
    }

    /// Resolves a single endpoint for diagnostics, falling back to the generator's default when unset.
    public static func reachabilityURL(forSelection selection: String?) -> URL {
        let fallback = AnisetteGenerator.defaultServerURL
        let value = selection?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !value.isEmpty, let canonicalURL = canonicalServerURL(value) else { return fallback }
        guard var components = URLComponents(url: canonicalURL, resolvingAgainstBaseURL: false) else {
            return fallback
        }
        if components.path == "/" { components.path = "" }
        return components.url ?? fallback
    }

    public static func canonicalServerURL(_ value: String) -> URL? {
        validatedServerURL(migratedEndpoint(value))
    }

    public static func validatedServerURL(_ value: String) -> URL? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(),
              let host = components.host, !host.isEmpty,
              (scheme == "https" || (scheme == "http" && isLANHost(host))),
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil else { return nil }
        return url
    }

    /// Plain HTTP is accepted only for an explicit local-network host, for QR-based LAN servers.
    private static func isLANHost(_ host: String) -> Bool {
        let normalized = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if normalized == "localhost" || normalized.hasSuffix(".local") || normalized == "::1" {
            return true
        }
        if normalized.contains(":"),
           ["fe8", "fe9", "fea", "feb", "fc", "fd"].contains(where: { normalized.hasPrefix($0) }) {
            return true
        }
        let octets = normalized.split(separator: ".").compactMap { UInt8($0) }
        guard octets.count == 4, normalized.split(separator: ".").count == 4 else { return false }
        return octets[0] == 10
            || octets[0] == 127
            || (octets[0] == 172 && (16...31).contains(octets[1]))
            || (octets[0] == 192 && octets[1] == 168)
            || (octets[0] == 169 && octets[1] == 254)
    }

    public static let defaultURL: URL = URLComponents(string: defaultURLString)?.url
        ?? URL(fileURLWithPath: "/")
}

/// Temporarily suppresses endpoints that have timed out or returned known rejection statuses.
public actor AnisetteServerCircuitBreaker {
    public static let shared = AnisetteServerCircuitBreaker()

    private let cooldown: TimeInterval
    private var unavailableUntil: [String: Date] = [:]

    public init(cooldown: TimeInterval = 60) {
        self.cooldown = max(1, cooldown)
    }

    public func canAttempt(_ url: URL, now: Date = .now) -> Bool {
        cooldownRemaining(for: url, now: now) == 0
    }

    public func cooldownRemaining(for url: URL, now: Date = .now) -> TimeInterval {
        let key = url.absoluteString
        guard let deadline = unavailableUntil[key] else { return 0 }
        let remaining = deadline.timeIntervalSince(now)
        if remaining <= 0 {
            unavailableUntil.removeValue(forKey: key)
            return 0
        }
        return remaining
    }

    public func recordFailure(_ error: any Error, for url: URL, now: Date = .now) {
        guard Self.isCircuitBreakingFailure(error) else { return }
        let duration: TimeInterval
        if let authenticationError = error as? AppleIDAuthenticationError,
           authenticationError.httpStatusCode == 503 {
            duration = 10 * 60
        } else {
            duration = cooldown
        }
        unavailableUntil[url.absoluteString] = now.addingTimeInterval(duration)
    }

    public func recordSuccess(for url: URL) {
        unavailableUntil.removeValue(forKey: url.absoluteString)
    }

    public static func isCircuitBreakingFailure(_ error: any Error) -> Bool {
        if let authenticationError = error as? AppleIDAuthenticationError {
            return authenticationError.httpStatusCode == 401
                || authenticationError.httpStatusCode == 503
                || authenticationError.grandSlamCode == "-80045"
        }
        if let urlError = error as? URLError {
            return urlError.code == .timedOut
        }
        return false
    }
}

/// Live result of a successful Anisette server probe.
public struct AnisetteServerHealth: Sendable, Equatable {
    public let serverURL: URL
    public let protocolVersion: String
    public let clientInfo: String
    public let userAgent: String
    public let checkedAt: Date
    public let hasMachineHeaders: Bool
    public let isProvisioned: Bool

    public init(
        serverURL: URL,
        protocolVersion: String,
        clientInfo: String,
        userAgent: String,
        checkedAt: Date = .now,
        hasMachineHeaders: Bool,
        isProvisioned: Bool
    ) {
        self.serverURL = serverURL
        self.protocolVersion = protocolVersion
        self.clientInfo = clientInfo
        self.userAgent = userAgent
        self.checkedAt = checkedAt
        self.hasMachineHeaders = hasMachineHeaders
        self.isProvisioned = isProvisioned
    }
}

protocol AnisetteProvisioningSocket: Sendable {
    func provision(
        at socketURL: URL,
        identifierBase64: String,
        startProvisioningData: String,
        requestTimeout: TimeInterval,
        finishProvisioning: @escaping @Sendable (String) async throws -> (ptm: String, tk: String)
    ) async throws -> Data
}

struct URLSessionAnisetteProvisioningSocket: AnisetteProvisioningSocket {
    func provision(
        at socketURL: URL,
        identifierBase64: String,
        startProvisioningData: String,
        requestTimeout: TimeInterval,
        finishProvisioning: @escaping @Sendable (String) async throws -> (ptm: String, tk: String)
    ) async throws -> Data {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = requestTimeout
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        let socketTask = session.webSocketTask(with: socketURL)
        socketTask.resume()
        defer { socketTask.cancel(with: .normalClosure, reason: nil) }

        while true {
            let message = try await AnisetteGenerator.receiveJSON(from: socketTask)
            switch (message["result"] as? String) ?? "" {
            case "GiveIdentifier":
                try await AnisetteGenerator.sendJSON(["identifier": identifierBase64], to: socketTask)
            case "GiveStartProvisioningData":
                try await AnisetteGenerator.sendJSON(["spim": startProvisioningData], to: socketTask)
            case "GiveEndProvisioningData":
                guard let cpim = message["cpim"] as? String else {
                    throw KagiError.unavailable("Anisette server omitted cpim during provisioning.")
                }
                let result = try await finishProvisioning(cpim)
                try await AnisetteGenerator.sendJSON(["ptm": result.ptm, "tk": result.tk], to: socketTask)
            case "ProvisioningSuccess":
                guard let encoded = message["adi_pb"] as? String,
                      let data = Data(base64Encoded: encoded),
                      !data.isEmpty else {
                    throw AnisetteGenerator.GenerationError.provisioningStateMissing
                }
                return data
            default:
                let detail = (message["message"] as? String) ?? (message["result"] as? String) ?? "unknown"
                throw KagiError.unavailable("Anisette v3 provisioning failed: \(detail)")
            }
        }
    }
}
