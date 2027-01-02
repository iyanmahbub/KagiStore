//
//  AnisetteServerPool.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import Foundation

public struct AnisetteServerProbeResult: Sendable, Equatable {
    public enum Outcome: Sendable, Equatable {
        case healthy
        case unhealthy
        case tooSlow
    }

    public let endpoint: URL
    public let latencyMilliseconds: Int?
    public let outcome: Outcome

    public init(endpoint: URL, latencyMilliseconds: Int?, outcome: Outcome) {
        self.endpoint = endpoint
        self.latencyMilliseconds = latencyMilliseconds
        self.outcome = outcome
    }
}

/// Bounds provider/identity failover during one native Apple sign-in.
public enum AnisetteServerFailoverPolicy {
    /// Includes the initial configured endpoint attempt.
    public static let maximumIdentityAttempts = 6
    public static let maximumAlternateAttempts = maximumIdentityAttempts - 1
    public static let maximumDuration: Duration = .seconds(75)
}

public struct AnisetteServerPool: Sendable {
    public let maximumProbeLatencyMilliseconds: Int
    public let maximumCandidateCount: Int

    public init(maximumProbeLatencyMilliseconds: Int = 2_000, maximumCandidateCount: Int = 12) {
        self.maximumProbeLatencyMilliseconds = max(1, maximumProbeLatencyMilliseconds)
        self.maximumCandidateCount = max(1, maximumCandidateCount)
    }

    public func orderedHealthyEndpoints(from results: [AnisetteServerProbeResult]) -> [URL] {
        let healthy = results.enumerated().filter { _, result in
            result.outcome == .healthy
                && (result.latencyMilliseconds ?? .max) <= maximumProbeLatencyMilliseconds
        }
        let ordered = healthy.sorted { lhs, rhs in
            let leftLatency = lhs.element.latencyMilliseconds ?? .max
            let rightLatency = rhs.element.latencyMilliseconds ?? .max
            if leftLatency == rightLatency { return lhs.offset < rhs.offset }
            return leftLatency < rightLatency
        }
        var seen = Set<String>()
        return ordered.compactMap { entry in
            guard seen.insert(entry.element.endpoint.absoluteString).inserted else { return nil }
            return entry.element.endpoint
        }.prefix(maximumCandidateCount).map { $0 }
    }
}
