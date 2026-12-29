//
//  ExpirySnapshot.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// What the app writes to the app group so the widgets can show expiry without
/// waking the app.
///
/// A widget timeline can only render what was written to disk, so this type is
/// the contract between the two processes: the app writes it after a refresh,
/// the widget reads it and renders *its* age honestly — a snapshot that has not
/// been updated in a day says so rather than pretending the numbers are current.
public struct ExpirySnapshot: Codable, Sendable, Equatable {
    /// One app's profile lifecycle.
    public struct Entry: Codable, Sendable, Equatable, Identifiable {
        public let bundleIdentifier: String
        public let name: String
        public let expiresAt: Date

        public var id: String { bundleIdentifier }

        public init(bundleIdentifier: String, name: String, expiresAt: Date) {
            self.bundleIdentifier = bundleIdentifier
            self.name = name
            self.expiresAt = expiresAt
        }
    }

    /// The whole snapshot, newest write wins.
    public let entries: [Entry]
    public let writtenAt: Date
    /// How many apps the library holds, even when only some have a profile date.
    public let appCount: Int
    /// Whether the last background refresh finished or failed, with the reason.
    public let lastRefresh: RefreshRecord?

    public struct RefreshRecord: Codable, Sendable, Equatable {
        public enum Outcome: String, Codable, Sendable, Equatable {
            case renewed
            case requiresSignIn
            case failed
        }

        public let outcome: Outcome
        public let at: Date
        public let detail: String?

        public init(outcome: Outcome, at: Date, detail: String? = nil) {
            self.outcome = outcome
            self.at = at
            self.detail = detail
        }
    }

    public init(
        entries: [Entry], writtenAt: Date, appCount: Int, lastRefresh: RefreshRecord? = nil
    ) {
        self.entries = entries
        self.writtenAt = writtenAt
        self.appCount = max(appCount, entries.count)
        self.lastRefresh = lastRefresh
    }

    /// The renewal window the app uses: a day before expiry.
    public static let renewalWindow: TimeInterval = 24 * 60 * 60
    /// A snapshot older than this is reported as stale on the widget.
    public static let stalenessLimit: TimeInterval = 6 * 60 * 60

    /// Entries sorted by expiry, soonest first — what the widget lists.
    public var soonestFirst: [Entry] {
        entries.sorted { lhs, rhs in
            lhs.expiresAt == rhs.expiresAt
                ? lhs.bundleIdentifier < rhs.bundleIdentifier : lhs.expiresAt < rhs.expiresAt
        }
    }

    public func expiringSoon(at now: Date) -> [Entry] {
        soonestFirst.filter { entry in
            let remaining = entry.expiresAt.timeIntervalSince(now)
            return remaining > 0 && remaining <= Self.renewalWindow
        }
    }

    public func expired(at now: Date) -> [Entry] {
        soonestFirst.filter { $0.expiresAt <= now }
    }

    public func isStale(at now: Date) -> Bool {
        now.timeIntervalSince(writtenAt) > Self.stalenessLimit
    }

    /// The headline the widget shows: the reason a user would look at it.
    public func headline(at now: Date) -> String {
        let expiredCount = expired(at: now).count
        if expiredCount > 0 {
            return expiredCount == 1 ? "1 app expired" : "\(expiredCount) apps expired"
        }
        let soon = expiringSoon(at: now)
        if let first = soon.first {
            return "\(first.name) — " + Self.countdown(until: first.expiresAt, from: now)
        }
        guard let furthest = soonestFirst.last else { return "No signed apps yet" }
        return "Next expiry in " + Self.countdown(until: furthest.expiresAt, from: now)
    }

    /// The subtitle: staleness and refresh state, never a fabricated "live" claim.
    public func subtitle(at now: Date) -> String {
        var parts: [String] = []
        let age = Self.ageText(since: writtenAt, now: now)
        parts.append(isStale(at: now) ? "Stale — updated \(age) ago" : "Updated \(age) ago")
        if let record = lastRefresh {
            switch record.outcome {
            case .renewed: parts.append("last refresh renewed")
            case .requiresSignIn: parts.append("sign-in needed")
            case .failed: parts.append("last refresh failed")
            }
        }
        return parts.joined(separator: " · ")
    }

    /// `3 d 4 h`, `5 h 12 m`, `42 m`; `Expired` once the date has passed.
    public static func countdown(until date: Date, from now: Date) -> String {
        let remaining = date.timeIntervalSince(now)
        guard remaining > 0 else { return "Expired" }
        let total = Int(remaining)
        let days = total / 86_400
        let hours = (total % 86_400) / 3_600
        let minutes = (total % 3_600) / 60
        if days > 0 { return "\(days) d \(hours) h" }
        if hours > 0 { return "\(hours) h \(minutes) m" }
        return "\(max(1, minutes)) m"
    }

    /// `just now`, `12 min`, `4 h`, `2 d`.
    public static func ageText(since date: Date, now: Date) -> String {
        let age = max(0, now.timeIntervalSince(date))
        if age < 60 { return "just now" }
        if age < 3_600 { return "\(Int(age / 60)) min" }
        if age < 86_400 { return "\(Int(age / 3_600)) h" }
        return "\(Int(age / 86_400)) d"
    }
}

/// The file name the app writes and the widget reads.
public enum ExpirySnapshotFile {
    public static let name = "expiry-snapshot.json"

    /// Reads a snapshot, returning `nil` for a missing or unreadable file so a
    /// widget shows its placeholder rather than a crash.
    public static func read(at url: URL) -> ExpirySnapshot? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(ExpirySnapshot.self, from: data)
    }

    /// Writes atomically: a widget must never read a half-written file.
    public static func write(_ snapshot: ExpirySnapshot, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(snapshot)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }
}
