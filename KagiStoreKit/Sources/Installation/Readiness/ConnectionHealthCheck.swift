//
//  ConnectionHealthCheck.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// One line of the connection checklist, and the rules that move it.
///
/// The four checks a person needs before an install can work — a network that
/// reaches the internet, a usable pairing record, a local UDP responder whose in-process self-test answers
/// and an Anisette server that responds — are modelled here as data so the
/// wizard's state machine is testable without a socket, a device or a server.
/// Nothing in this file performs I/O; the app supplies each verdict.
public struct ConnectionCheck: Identifiable, Equatable, Sendable {
    /// The checks in the order they run: each one can make the next impossible,
    /// so a failure is reported at the earliest point that explains it.
    public enum Kind: String, CaseIterable, Sendable {
        case network
        case pairing
        case tunnel
        case anisette

        /// The next check, or nil for the last one.
        public var next: Kind? {
            let all = Kind.allCases
            guard let index = all.firstIndex(of: self), index + 1 < all.count else { return nil }
            return all[index + 1]
        }
    }

    /// A verdict, plus the words that explain it.
    public enum Verdict: Equatable, Sendable {
        case waiting
        case running
        case passed
        /// Works, but something about it will bite later (a hotspot, a slow server).
        case warning
        case failed

        public var isTerminal: Bool {
            switch self {
            case .passed, .warning, .failed: return true
            case .waiting, .running: return false
            }
        }

        public var isFailure: Bool { self == .failed }
    }

    public let kind: Kind
    public var verdict: Verdict
    /// What was found, in the user's words. Shown under the title.
    public var detail: String
    /// The one action that would fix a failure, when there is one.
    public var remedy: String?

    public init(
        kind: Kind,
        verdict: Verdict = .waiting,
        detail: String = "",
        remedy: String? = nil
    ) {
        self.kind = kind
        self.verdict = verdict
        self.detail = detail
        self.remedy = remedy
    }

    public var id: String { kind.rawValue }

    /// Moves a check to a verdict and, when it is a failure with a fix, names the
    /// fix. A passing check never carries a remedy: a button that offers to fix
    /// something that already works is worse than no button.
    public mutating func settle(_ verdict: Verdict, detail: String, remedy: String? = nil) {
        self.verdict = verdict
        self.detail = detail
        self.remedy = verdict.isFailure ? remedy : nil
    }
}

/// The checklist itself: a fixed set of four checks and the rules for walking it.
public struct ConnectionChecklist: Equatable, Sendable {
    public private(set) var checks: [ConnectionCheck]

    public init() {
        checks = ConnectionCheck.Kind.allCases.map { ConnectionCheck(kind: $0) }
    }

    public init(checks: [ConnectionCheck]) {
        self.checks = checks
    }

    public subscript(kind: ConnectionCheck.Kind) -> ConnectionCheck {
        get { checks.first { $0.kind == kind } ?? ConnectionCheck(kind: kind) }
        set {
            guard let index = checks.firstIndex(where: { $0.kind == kind }) else { return }
            checks[index] = newValue
        }
    }

    /// The check that should run now: the first that is not finished. The order
    /// is the order of `Kind.allCases`, so a later check never runs ahead of an
    /// earlier one that has not been answered.
    public var nextPending: ConnectionCheck.Kind? {
        checks.first { !$0.verdict.isTerminal }?.kind
    }

    public var isFinished: Bool { nextPending == nil }

    public var failures: [ConnectionCheck] { checks.filter { $0.verdict.isFailure } }

    public var warnings: [ConnectionCheck] { checks.filter { $0.verdict == .warning } }

    /// True when nothing failed: the wizard's own "you can install" answer.
    public var isHealthy: Bool { failures.isEmpty }

    /// One sentence for the top of the screen.
    public var summary: String {
        if let pending = nextPending {
            return "Checking \(pending.rawValue)…"
        }
        let failed = failures.count
        if failed == 1 {
            return "One check failed. Fix it below and run the check again."
        }
        if failed > 1 {
            return "\(failed) checks failed. Fix them in order."
        }
        if !warnings.isEmpty {
            return "Everything works, with \(warnings.count) thing(s) worth noticing."
        }
        return "Everything works. Installation can proceed."
    }

    public mutating func reset() {
        checks = ConnectionCheck.Kind.allCases.map { ConnectionCheck(kind: $0) }
    }
}

/// Picking the Anisette server to keep, from measured round trips.
public enum AnisetteLatencyRanking {
    /// One measured endpoint.
    public struct Measurement: Equatable, Sendable {
        public let serverURL: URL
        /// Round-trip time in milliseconds, or nil when the probe failed.
        public let milliseconds: Int?

        public init(serverURL: URL, milliseconds: Int?) {
            self.serverURL = serverURL
            self.milliseconds = milliseconds
        }

        public var isHealthy: Bool { milliseconds != nil }
    }

    /// The fastest server that answered, or nil when none did.
    ///
    /// Only measured servers are considered: a configured endpoint that never
    /// answered is not a candidate, however close it looks on the map.
    public static func fastest(
        among measurements: [Measurement],
        current: URL? = nil
    ) -> Measurement? {
        measurements
            .filter { $0.isHealthy }
            .min { left, right in
                let leftMS = left.milliseconds ?? .max
                let rightMS = right.milliseconds ?? .max
                if leftMS != rightMS { return leftMS < rightMS }
                // A tie keeps the configured server, so a healthy setup is not
                // switched out from under the user for no measurable gain.
                if let current {
                    if left.serverURL == current { return true }
                    if right.serverURL == current { return false }
                }
                return left.serverURL.absoluteString < right.serverURL.absoluteString
            }
    }

    /// True when the fastest healthy server is not the one in use.
    public static func shouldSwitch(
        among measurements: [Measurement],
        current: URL?
    ) -> Bool {
        guard let best = fastest(among: measurements, current: current) else { return false }
        guard let current else { return true }
        return best.serverURL != current
    }

    /// "412 ms" style detail, or the reason a server is not in the running.
    public static func describing(_ measurement: Measurement) -> String {
        guard let milliseconds = measurement.milliseconds else {
            return "No response"
        }
        return "\(milliseconds) ms"
    }
}
