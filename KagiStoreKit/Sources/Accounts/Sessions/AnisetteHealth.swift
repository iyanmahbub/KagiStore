//
//  AnisetteHealth.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// What is known about the anisette server this device is pointed at.
///
/// Anisette is the machine identity Apple expects beside a sign-in. KagiStore
/// ships no endpoint of its own, so the only honest status is one built from
/// observations: when this server last answered, what it answered with, and how
/// old that answer is. Nothing here contacts a server; it turns what a caller
/// already measured into one of five states and a sentence a person can act on.
public enum AnisetteHealthStatus: String, Sendable, Equatable, CaseIterable {
    /// No server configured, or nothing measured yet.
    case notConfigured
    /// The last attempt succeeded and the answer is recent.
    case healthy
    /// The last attempt succeeded, but the answer is older than the policy allows.
    case stale
    /// The server answered, but with a refusal the app cannot retry its way past.
    case refusing
    /// The last attempt did not reach the server at all.
    case unreachable
    /// The address is plain HTTP to somewhere other than this device.
    case insecure

    /// The row title used by the settings screen and the site.
    public var title: String {
        switch self {
        case .notConfigured: return "Not configured"
        case .healthy: return "Healthy"
        case .stale: return "Stale"
        case .refusing: return "Refusing"
        case .unreachable: return "Unreachable"
        case .insecure: return "Insecure address"
        }
    }

    /// The sentence under the row: what it means and the smallest fix.
    public var detail: String {
        switch self {
        case .notConfigured:
            return "No anisette server is configured. Signing needs one; this build ships none."
        case .healthy:
            return "The last request succeeded recently. Nothing to do."
        case .stale:
            return "The last successful answer is older than the policy allows. Ask the server again before signing."
        case .refusing:
            return "The server answered but refused. Check the address and, if it is someone else's, whether it still serves this device."
        case .unreachable:
            return "The server could not be reached. Check the address and the network, then try again."
        case .insecure:
            return "That address is plain HTTP on a network address. A machine identity relay should be HTTPS, or loopback on this device."
        }
    }

    /// Whether signing may proceed without a person looking at this first.
    public var permitsSigning: Bool {
        self == .healthy
    }
}

/// One measurement of an anisette server.
public struct AnisetteHealthReport: Equatable, Sendable {
    public let serverURL: URL?
    /// When the server last answered successfully, if it ever did.
    public let lastSuccessAt: Date?
    /// The refusal code or message from the most recent attempt, if it refused.
    public let lastFailure: String?
    /// Whether the most recent attempt reached the server at all.
    public let lastAttemptReachedServer: Bool

    public init(
        serverURL: URL?,
        lastSuccessAt: Date? = nil,
        lastFailure: String? = nil,
        lastAttemptReachedServer: Bool = true
    ) {
        self.serverURL = serverURL
        self.lastSuccessAt = lastSuccessAt
        self.lastFailure = lastFailure
        self.lastAttemptReachedServer = lastAttemptReachedServer
    }

    /// The policy the site publishes in `data/anisette.json`.
    public static let maximumAge: TimeInterval = 86_400

    /// The status, from the measurement and the published policy.
    public func status(now: Date = Date()) -> AnisetteHealthStatus {
        guard let serverURL else { return .notConfigured }
        guard !Self.isInsecure(serverURL) else { return .insecure }
        if !lastAttemptReachedServer { return .unreachable }
        if let failure = lastFailure, !failure.isEmpty { return .refusing }
        guard let lastSuccessAt else { return .notConfigured }
        if now.timeIntervalSince(lastSuccessAt) > Self.maximumAge { return .stale }
        return .healthy
    }

    /// Loopback or HTTPS. Anything else would send a device identity in clear
    /// text over the network, which is exactly what the published policy forbids.
    public static func isInsecure(_ url: URL) -> Bool {
        let scheme = url.scheme?.lowercased()
        if scheme == "https" { return false }
        if scheme == "http" {
            let host = url.host?.lowercased() ?? ""
            return !(host == "127.0.0.1" || host == "localhost" || host == "::1")
        }
        return true
    }

    /// A one-line summary for a diagnostics row.
    public func summary(now: Date = Date()) -> String {
        "\(status(now: now).title) — \(status(now: now).detail)"
    }
}
