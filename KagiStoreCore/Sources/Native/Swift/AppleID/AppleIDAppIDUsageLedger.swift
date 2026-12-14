// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Rolling seven-day App ID creation usage tracked independently for each developer team.
/// Apple does not return a dependable creation timestamp for every registered App ID, so the
/// ledger records only IDs this client successfully created and never charges re-signing.
public enum AppleIDAppIDUsageLedger {
    public static let weeklyLimit = 10
    private static let retention: TimeInterval = 7 * 24 * 60 * 60
    private static let keyPrefix = "apple-id-app-id-creation-ledger-v1."

    public struct Status: Equatable, Sendable {
        public let recentCreationDates: [Date]
        public let weeklyLimit: Int

        public var used: Int { recentCreationDates.count }
        public var remaining: Int { max(0, weeklyLimit - used) }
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
                if let nextAvailableDate {
                    return "This Apple ID has reached Apple's limit of 10 new App IDs per rolling week. "
                        + "Try again after \(nextAvailableDate.formatted(date: .abbreviated, time: .shortened)). "
                        + "Signing an existing App ID does not use another slot."
                }
                return "This Apple ID has reached Apple's limit of 10 new App IDs per rolling week. "
                    + "Signing an existing App ID does not use another slot."
            }
        }
    }

    public static func status(
        teamIdentifier: String,
        now: Date = .now,
        defaults: UserDefaults = .standard
    ) -> Status {
        let events = creationEvents(teamIdentifier: teamIdentifier, defaults: defaults)
        let cutoff = now.addingTimeInterval(-retention).timeIntervalSince1970
        let recent = events.values
            .filter { $0 > cutoff && $0 <= now.timeIntervalSince1970 }
            .sorted()
            .map { Date(timeIntervalSince1970: $0) }
        return Status(recentCreationDates: recent, weeklyLimit: weeklyLimit)
    }

    /// Records a successful create operation once per team and bundle identifier.
    public static func recordCreated(
        bundleIdentifier: String,
        teamIdentifier: String,
        createdAt: Date = .now,
        defaults: UserDefaults = .standard
    ) {
        let identifier = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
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
