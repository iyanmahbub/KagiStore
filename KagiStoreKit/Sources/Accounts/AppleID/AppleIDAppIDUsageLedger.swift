//
//  AppleIDAppIDUsageLedger.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// The ten App IDs a free Apple ID may create in a rolling week, counted per team.
///
/// Apple's portal does not return a dependable creation timestamp for every App
/// ID, and it reports an exhausted allowance as a generic failure that names no
/// remedy. This ledger therefore records only the App IDs *this app* created and
/// never charges a re-sign, which makes the local count a lower bound: it can
/// under-report by whatever was created elsewhere, but it cannot refuse a
/// creation that would have succeeded because re-signing an existing App ID was
/// counted as a new one.
///
/// The count is stored in `UserDefaults`, not the keychain: it is usage history,
/// not a credential, and a team identifier in a defaults key is already published
/// on every profile the account issues.
public enum AppleIDAppIDUsageLedger {
    /// Apple's limit for a free account, per rolling week.
    public static let weeklyLimit = 10
    private static let retention: TimeInterval = 7 * 24 * 60 * 60
    private static let keyPrefix = "apple-id-app-id-creation-ledger-v1."

    public struct Status: Equatable, Sendable {
        public let recentCreationDates: [Date]
        public let weeklyLimit: Int

        public var used: Int { recentCreationDates.count }
        public var remaining: Int { max(0, weeklyLimit - used) }
        /// When the oldest charge in the window expires, which is when a slot
        /// becomes free again. `nil` while slots remain.
        public var nextAvailableDate: Date? {
            guard used >= weeklyLimit else { return nil }
            return recentCreationDates.first?.addingTimeInterval(7 * 24 * 60 * 60)
        }
        public var canCreateAppID: Bool { used < weeklyLimit }
    }

    public enum UsageError: LocalizedError, Equatable {
        case weeklyLimitReached(nextAvailableDate: Date?)

        public var errorDescription: String? {
            switch self {
            case .weeklyLimitReached(let nextAvailableDate):
                let limit =
                    "This Apple ID has reached Apple's limit of 10 new App IDs per rolling week. "
                    + "Signing an existing App ID does not use another slot."
                guard let nextAvailableDate else { return limit }
                return limit
                    + " A slot frees on \(nextAvailableDate.formatted(date: .abbreviated, time: .shortened))."
            }
        }
    }

    /// The charges inside the current seven-day window for one team.
    public static func status(
        teamIdentifier: String,
        now: Date = .now,
        defaults: UserDefaults = .standard
    ) -> Status {
        let events = creationEvents(teamIdentifier: teamIdentifier, defaults: defaults)
        let cutoff = now.addingTimeInterval(-retention).timeIntervalSince1970
        let recent =
            events.values
            .filter { $0 > cutoff && $0 <= now.timeIntervalSince1970 }
            .sorted()
            .map { Date(timeIntervalSince1970: $0) }
        return Status(recentCreationDates: recent, weeklyLimit: weeklyLimit)
    }

    /// Records a successful creation once per team and bundle identifier.
    ///
    /// Recording the same identifier twice does not charge twice: the portal
    /// returns the existing App ID instead of creating one, and this ledger has
    /// to agree with that or it would refuse a re-install.
    public static func recordCreated(
        bundleIdentifier: String,
        teamIdentifier: String,
        createdAt: Date = .now,
        defaults: UserDefaults = .standard
    ) {
        let identifier = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let team = teamIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !identifier.isEmpty, !team.isEmpty else { return }
        var events = creationEvents(teamIdentifier: team, defaults: defaults)
        let cutoff = createdAt.addingTimeInterval(-retention).timeIntervalSince1970
        events = events.filter { $0.value > cutoff }
        if events[identifier] == nil {
            events[identifier] = createdAt.timeIntervalSince1970
        }
        defaults.set(events, forKey: keyPrefix + team)
    }

    /// Refuses locally when the window is full, so the failure names the limit
    /// and the date it clears instead of surfacing the portal's generic error.
    public static func requireCreationCapacity(
        teamIdentifier: String,
        now: Date = .now,
        defaults: UserDefaults = .standard
    ) throws {
        let current = status(teamIdentifier: teamIdentifier, now: now, defaults: defaults)
        guard current.canCreateAppID else {
            throw UsageError.weeklyLimitReached(nextAvailableDate: current.nextAvailableDate)
        }
    }

    private static func creationEvents(
        teamIdentifier: String,
        defaults: UserDefaults
    ) -> [String: Double] {
        let team = teamIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return defaults.dictionary(forKey: keyPrefix + team) as? [String: Double] ?? [:]
    }
}
