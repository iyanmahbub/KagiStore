//
//  ExpiryReminderPlan.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Which local reminders to post for the profiles this app signed.
///
/// A seven-day profile is the normal case, so the useful reminders are "three
/// days left" and "one day left". Turning that into notifications has three
/// traps, and each one is a rule here rather than a comment in the scheduler:
///
/// - **No duplicate alerts.** The identifier is derived from the app, the expiry
///   instant and the lead time, so scheduling the same reminder twice replaces
///   it instead of adding a second banner.
/// - **No reminders in the past.** A profile that expires in two hours has no
///   "three days left" moment, and asking the system to post one at a time that
///   has passed is how a queue fills with alerts that fire at once.
/// - **No reminders about something already gone.** An expired profile is not a
///   reminder; the My Apps row already says "Expired".
///
/// The plan is pure: it decides identifiers, fire dates and copy. The app's
/// `UNUserNotificationCenter` scheduler only posts what comes out of here.
public struct ExpiryReminderPlan: Sendable, Equatable {
    /// One notification to post.
    public struct Reminder: Sendable, Equatable, Hashable, Identifiable {
        /// Stable across scheduling passes; the system replaces by this value.
        public let id: String
        public let bundleIdentifier: String
        public let name: String
        public let expiresAt: Date
        /// When the banner should appear.
        public let fireAt: Date
        /// How long before expiry this reminder sits.
        public let leadTime: TimeInterval
        public let title: String
        public let body: String
    }

    /// The lead times offered in Settings, from earliest warning to latest.
    public enum LeadTime: String, Sendable, Equatable, CaseIterable, Codable {
        /// Three days before expiry.
        case threeDays
        /// One day before expiry.
        case oneDay

        public var interval: TimeInterval {
            switch self {
            case .threeDays: return 3 * 24 * 60 * 60
            case .oneDay: return 24 * 60 * 60
            }
        }

        public var title: String {
            switch self {
            case .threeDays: return "3 days before"
            case .oneDay: return "1 day before"
            }
        }
    }

    /// The default pair, which is what a seven-day free-account profile needs.
    public static let standard = ExpiryReminderPlan(leadTimes: [.threeDays, .oneDay])

    /// Only the last-day warning, for people who find three days noisy.
    public static let lastDayOnly = ExpiryReminderPlan(leadTimes: [.oneDay])

    /// Never post anything. The row still counts down.
    public static let off = ExpiryReminderPlan(leadTimes: [])

    public let leadTimes: [LeadTime]
    /// One pass never queues more than this; a library this large needs a
    /// different reminder strategy, not a longer queue.
    public let maximumReminders: Int
    /// A fire date this close to now is treated as "now" rather than skipped.
    public let minimumLead: TimeInterval

    public init(
        leadTimes: [LeadTime] = [.threeDays, .oneDay],
        maximumReminders: Int = 64,
        minimumLead: TimeInterval = 60
    ) {
        // Longest lead first so identifiers and the queue read chronologically
        // per app, and duplicates from a caller cannot double a lead time.
        var seen = Set<LeadTime>()
        self.leadTimes =
            leadTimes
            .sorted { $0.interval > $1.interval }
            .filter { seen.insert($0).inserted }
        self.maximumReminders = max(0, maximumReminders)
        self.minimumLead = max(0, minimumLead)
    }

    public var isEnabled: Bool { !leadTimes.isEmpty && maximumReminders > 0 }

    /// The reminders to post for `entries`, soonest first.
    ///
    /// Duplicate entries for the same app and expiry instant are collapsed: two
    /// library rows that agree about the profile are one reminder.
    public func reminders(for entries: [ExpirySnapshot.Entry], at now: Date) -> [Reminder] {
        guard isEnabled else { return [] }
        var seenDestinations = Set<String>()
        var reminders: [Reminder] = []
        for entry in entries.sorted(by: { $0.expiresAt < $1.expiresAt }) {
            guard entry.expiresAt > now else { continue }
            let destination = "\(entry.bundleIdentifier)@\(entry.expiresAt.timeIntervalSince1970)"
            guard seenDestinations.insert(destination).inserted else { continue }
            for leadTime in leadTimes {
                let fireAt = entry.expiresAt.addingTimeInterval(-leadTime.interval)
                guard fireAt > now.addingTimeInterval(-minimumLead) else { continue }
                reminders.append(
                    Reminder(
                        id: identifier(
                            bundleIdentifier: entry.bundleIdentifier,
                            expiresAt: entry.expiresAt, leadTime: leadTime),
                        bundleIdentifier: entry.bundleIdentifier,
                        name: entry.name,
                        expiresAt: entry.expiresAt,
                        fireAt: max(fireAt, now.addingTimeInterval(minimumLead)),
                        leadTime: leadTime.interval,
                        title: Self.title(name: entry.name, leadTime: leadTime),
                        body: Self.body(name: entry.name, leadTime: leadTime)))
            }
        }
        return Array(
            reminders.sorted {
                $0.fireAt == $1.fireAt
                    ? $0.id < $1.id : $0.fireAt < $1.fireAt
            }
            .prefix(maximumReminders))
    }

    /// The identifier the system uses to replace rather than duplicate.
    public func identifier(
        bundleIdentifier: String, expiresAt: Date, leadTime: LeadTime
    ) -> String {
        let epoch = Int(expiresAt.timeIntervalSince1970.rounded(.down))
        return "expiry.\(bundleIdentifier).\(epoch).\(Int(leadTime.interval))"
    }

    /// Every identifier this build could have scheduled, for cleanup.
    public static let identifierPrefix = "expiry."

    static func title(name: String, leadTime: LeadTime) -> String {
        switch leadTime {
        case .threeDays: return "\(name) expires in 3 days"
        case .oneDay: return "\(name) expires tomorrow"
        }
    }

    static func body(name: String, leadTime: LeadTime) -> String {
        switch leadTime {
        case .threeDays:
            return "Renew the profile in KagiStore before it lapses; an expired profile "
                + "stops the app from launching."
        case .oneDay:
            return "Open My Apps and renew \(name) today, or sign it again if the profile "
                + "has already lapsed."
        }
    }
}

/// The reminders that already fired, so a relaunch does not repeat them.
///
/// The system replaces a pending request with the same identifier, but it will
/// not remember one it has already delivered: without this ledger, every refresh
/// would re-post "expires tomorrow" for an app the user has already been told
/// about.
public struct ExpiryReminderLedger: Codable, Sendable, Equatable {
    /// Identifier to the instant it was delivered at.
    public private(set) var fired: [String: Date]

    public init(fired: [String: Date] = [:]) {
        self.fired = fired
    }

    public func hasFired(_ identifier: String) -> Bool {
        fired[identifier] != nil
    }

    /// Records a delivery. A repeat delivery keeps the earliest instant, which is
    /// what "we already told them" means.
    public mutating func markFired(_ identifier: String, at instant: Date) {
        guard identifier.hasPrefix(ExpiryReminderPlan.identifierPrefix) else { return }
        if let existing = fired[identifier] {
            fired[identifier] = min(existing, instant)
        } else {
            fired[identifier] = instant
        }
    }

    /// Drops records older than `cutoff`, returning how many went.
    ///
    /// A ledger that grows forever is a slow leak; the reminders it describes are
    /// all in the past once their expiry instant has gone.
    @discardableResult
    public mutating func prune(before cutoff: Date) -> Int {
        let stale = fired.filter { $0.value < cutoff }.map(\.key)
        for key in stale { fired.removeValue(forKey: key) }
        return stale.count
    }

    /// Filters a plan down to the reminders that have not already been delivered.
    public func undelivered(_ reminders: [ExpiryReminderPlan.Reminder]) -> [ExpiryReminderPlan.Reminder] {
        reminders.filter { !hasFired($0.id) }
    }

    /// Encodes for storage; the ledger is small and the encoding is stable.
    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }

    public static func decoded(from data: Data) -> ExpiryReminderLedger {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(ExpiryReminderLedger.self, from: data))
            ?? ExpiryReminderLedger()
    }
}
