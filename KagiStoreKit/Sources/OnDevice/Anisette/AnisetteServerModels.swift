//
//  AnisetteServerModels.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import CryptoKit
import Foundation

/// Modular Anisette v3 machine-identity generation shared by every Free Apple ID flow.
///
/// The generator owns the machine `identifier`, the provisioned `adi_pb` state, and the
/// per-request one-time password derived from those values, so `AppleIDSigningService`
/// only has to attach the resulting headers to Apple requests.
public enum AnisetteServerCatalog {
    /// The server selected when a user has not configured a custom endpoint.
    /// Reserved, non-routable URL used only where legacy APIs require a concrete value.
    /// Production authorization must receive a user-configured, validated endpoint.
    public static let defaultURLString = "https://anisette.invalid"

    /// Rewrites legacy built-in endpoint hosts while preserving any endpoint path or port.
    public static func migratedEndpoint(_ value: String) -> String {
        guard let url = validatedServerURL(value),
            let host = url.host?.lowercased(),
            let replacement = legacyHostMigrations[host],
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else {
            return value
        }
        components.host = replacement
        return components.url?.absoluteString ?? value
    }

    private static let legacyHostMigrations: [String: String] = [:]

    /// Known endpoints offered in the account sign-in flow. No third-party
    /// endpoints ship with KagiStore; Auto uses only URLs the user saved.
    public static let serverURLStrings: [String] = []

    public static let savedEndpointsDefaultsKey = "anisetteSavedServerURLs"

    /// Saved user endpoints are configuration, not a trust assertion. Each
    /// endpoint keeps its own ADI identity unless a future verified catalog
    /// explicitly declares a shared compatibility family.
    public static func savedUserEndpoints(defaults: UserDefaults = .standard) -> [URL] {
        let raw = defaults.string(forKey: savedEndpointsDefaultsKey) ?? ""
        var seen = Set<String>()
        return raw.split(whereSeparator: \.isNewline).compactMap { line in
            guard let url = validatedServerURL(String(line)) else { return nil }
            let key = url.absoluteString
            guard seen.insert(key).inserted else { return nil }
            return url
        }.prefix(8).map { $0 }
    }

    /// ADI blobs may cross endpoints only when both endpoints have an explicit,
    /// matching compatibility declaration. No current built-in endpoint has
    /// such a declaration, so URL equality is the only implicit safe case.
    public static func canReuseIdentity(
        from sourceURL: URL,
        to targetURL: URL,
        sourceCompatibilityGroup: String? = nil,
        targetCompatibilityGroup: String? = nil
    ) -> Bool {
        let source = canonicalServerURL(sourceURL.absoluteString)?.absoluteString
        let target = canonicalServerURL(targetURL.absoluteString)?.absoluteString
        if let source, source == target { return true }
        guard let sourceCompatibilityGroup, let targetCompatibilityGroup else { return false }
        let lhs = sourceCompatibilityGroup.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let rhs = targetCompatibilityGroup.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return !lhs.isEmpty && lhs == rhs
    }

    /// Ordered concrete endpoints for Auto. A configured custom URL remains a single candidate.
    public static func candidateURLs(forSelection selection: String?) -> [URL] {
        let value = selection?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return switch value.lowercased() {
        case "", "auto", "default": serverURLStrings.compactMap(validatedServerURL)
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
            !host.lowercased().hasSuffix(".invalid"),
            scheme == "https" || (scheme == "http" && isLANHost(host)),
            components.user == nil, components.password == nil,
            components.query == nil, components.fragment == nil
        else { return nil }
        return url
    }

    /// Plain HTTP is accepted only for an explicit local-network host, for QR-based LAN servers.
    private static func isLANHost(_ host: String) -> Bool {
        let normalized = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if normalized == "localhost" || normalized.hasSuffix(".local") || normalized == "::1" {
            return true
        }
        if normalized.contains(":"),
            ["fe8", "fe9", "fea", "feb", "fc", "fd"].contains(where: { normalized.hasPrefix($0) })
        {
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

    public static let defaultURL: URL =
        URLComponents(string: defaultURLString)?.url
        ?? URL(fileURLWithPath: "/")
}

/// A timeout raised while talking to an Anisette endpoint (not to Apple).
struct AnisetteServerTransportError: Error, Sendable, Equatable {
    let urlErrorCode: Int
}

/// Temporarily suppresses unavailable Anisette endpoints and remembers that
/// decision across launches. Stored keys are SHA-256 endpoint fingerprints;
/// raw custom server URLs are not written to preferences.
public actor AnisetteServerCircuitBreaker {
    public static let shared = AnisetteServerCircuitBreaker()
    public static let defaultStorageKey = "app.kagistore.anisette.server-circuit-breaker.v1"

    private let cooldown: TimeInterval
    private let defaults: UserDefaults
    private let storageKey: String
    private var unavailableUntil: [String: Date]

    public init(
        cooldown: TimeInterval = 60,
        defaults: UserDefaults = .standard,
        storageKey: String = AnisetteServerCircuitBreaker.defaultStorageKey
    ) {
        self.cooldown = max(1, cooldown)
        self.defaults = defaults
        self.storageKey = storageKey

        let now = Date()
        let stored = defaults.dictionary(forKey: storageKey) as? [String: Double] ?? [:]
        var restored: [String: Date] = [:]
        for (key, timestamp) in stored where timestamp > now.timeIntervalSince1970 {
            restored[key] = Date(timeIntervalSince1970: timestamp)
        }
        unavailableUntil = restored
        if restored.count != stored.count {
            let values = restored.mapValues(\.timeIntervalSince1970)
            defaults.set(values, forKey: storageKey)
        }
    }

    public func canAttempt(_ url: URL, now: Date = .now) -> Bool {
        cooldownRemaining(for: url, now: now) == 0
    }

    public func cooldownRemaining(for url: URL, now: Date = .now) -> TimeInterval {
        let key = Self.endpointFingerprint(url)
        guard let deadline = unavailableUntil[key] else { return 0 }
        let remaining = deadline.timeIntervalSince(now)
        if remaining <= 0 {
            unavailableUntil.removeValue(forKey: key)
            persist(now: now)
            return 0
        }
        return remaining
    }

    public func recordFailure(_ error: any Error, for url: URL, now: Date = .now) {
        guard Self.isCircuitBreakingFailure(error) else { return }
        let duration: TimeInterval
        if let authenticationError = error as? AppleIDAuthenticationError,
            authenticationError.httpStatusCode == 503
        {
            duration = 10 * 60
        } else {
            duration = cooldown
        }
        unavailableUntil[Self.endpointFingerprint(url)] = now.addingTimeInterval(duration)
        persist(now: now)
    }

    public func recordSuccess(for url: URL) {
        guard unavailableUntil.removeValue(forKey: Self.endpointFingerprint(url)) != nil else { return }
        persist()
    }

    public static func isCircuitBreakingFailure(_ error: any Error) -> Bool {
        if let authenticationError = error as? AppleIDAuthenticationError {
            if authenticationError.origin == .appleService {
                // Apple explicitly rejected the generated machine identity;
                // cool down this endpoint before Auto tries it again.
                return authenticationError.kind == .anisetteRejected
            }
            return authenticationError.httpStatusCode == 401
                || authenticationError.httpStatusCode == 503
                || authenticationError.grandSlamCode == "-80045"
        }
        if let transportError = error as? AnisetteServerTransportError {
            return transportError.urlErrorCode == URLError.timedOut.rawValue
        }
        return false
    }

    private static func endpointFingerprint(_ url: URL) -> String {
        let identity =
            AnisetteServerCatalog.canonicalServerURL(url.absoluteString)?.absoluteString
            ?? url.absoluteString
        let digest = SHA256.hash(Data(identity.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private func persist(now: Date = .now) {
        let live =
            unavailableUntil
            .filter { $0.value > now }
            .sorted { $0.value > $1.value }
            .prefix(64)
        let values = Dictionary(
            uniqueKeysWithValues: live.map {
                ($0.key, $0.value.timeIntervalSince1970)
            })
        defaults.set(values, forKey: storageKey)
        unavailableUntil = Dictionary(uniqueKeysWithValues: live.map { ($0.key, $0.value) })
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

/// Raised when one Anisette provisioning WebSocket step exceeds its deadline.
struct AnisetteProvisioningStepTimeout: Error, Sendable, Equatable {}

struct URLSessionAnisetteProvisioningSocket: AnisetteProvisioningSocket {
    static let maximumStepTimeout: TimeInterval = 15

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

        let stepTimeout = min(max(1, requestTimeout), Self.maximumStepTimeout)
        while true {
            let messageData = try await Self.withStepTimeout(seconds: stepTimeout, socketTask: socketTask) {
                try await AnisetteGenerator.receiveData(from: socketTask)
            }
            guard let message = (try? JSONSerialization.jsonObject(with: messageData)) as? [String: Any] else {
                throw AppleIDServiceError.unavailable("Received malformed JSON from the Anisette WebSocket.")
            }
            switch (message["result"] as? String) ?? "" {
            case "GiveIdentifier":
                try await Self.withStepTimeout(seconds: stepTimeout, socketTask: socketTask) {
                    try await AnisetteGenerator.sendJSON(["identifier": identifierBase64], to: socketTask)
                }
            case "GiveStartProvisioningData":
                try await Self.withStepTimeout(seconds: stepTimeout, socketTask: socketTask) {
                    try await AnisetteGenerator.sendJSON(["spim": startProvisioningData], to: socketTask)
                }
            case "GiveEndProvisioningData":
                guard let cpim = message["cpim"] as? String else {
                    throw AppleIDServiceError.unavailable("Anisette server omitted cpim during provisioning.")
                }
                let result = try await Self.withStepTimeout(seconds: stepTimeout, socketTask: socketTask) {
                    try await finishProvisioning(cpim)
                }
                try await Self.withStepTimeout(seconds: stepTimeout, socketTask: socketTask) {
                    try await AnisetteGenerator.sendJSON(["ptm": result.ptm, "tk": result.tk], to: socketTask)
                }
            case "ProvisioningSuccess":
                guard let encoded = message["adi_pb"] as? String,
                    let data = Data(base64Encoded: encoded),
                    !data.isEmpty
                else {
                    throw AnisetteGenerator.GenerationError.provisioningStateMissing
                }
                return data
            default:
                let detail = (message["message"] as? String) ?? (message["result"] as? String) ?? "unknown"
                throw AppleIDServiceError.unavailable("Anisette v3 provisioning failed: \(detail)")
            }
        }
    }

    static func withStepTimeout<T: Sendable>(
        seconds: TimeInterval,
        socketTask: URLSessionWebSocketTask,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        let bounded = max(0.001, min(seconds, maximumStepTimeout))
        let nanoseconds = UInt64(bounded * 1_000_000_000)
        return try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(nanoseconds: nanoseconds)
                throw AnisetteProvisioningStepTimeout()
            }
            do {
                guard let result = try await group.next() else {
                    throw AnisetteProvisioningStepTimeout()
                }
                group.cancelAll()
                return result
            } catch {
                group.cancelAll()
                socketTask.cancel(with: .goingAway, reason: nil)
                throw error
            }
        }
    }
}
