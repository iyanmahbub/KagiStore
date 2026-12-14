// Copyright (c) KagiStore. All rights reserved.

import Foundation

public struct ExpiryReminderOccurrence: Sendable, Equatable, Identifiable {
    public let hoursBeforeExpiry: Int
    public let fireDate: Date

    public var id: Int { hoursBeforeExpiry }

    public init(hoursBeforeExpiry: Int, fireDate: Date) {
        self.hoursBeforeExpiry = hoursBeforeExpiry
        self.fireDate = fireDate
    }
}

public enum ExpiryReminderPlanner {
    public static let reminderHoursBeforeExpiry = [24, 6]

    public static func occurrences(expirationDate: Date, now: Date) -> [ExpiryReminderOccurrence] {
        guard expirationDate > now else { return [] }
        return reminderHoursBeforeExpiry.compactMap { hours in
            let fireDate = expirationDate.addingTimeInterval(-TimeInterval(hours) * 3_600)
            guard fireDate > now, fireDate < expirationDate else { return nil }
            return ExpiryReminderOccurrence(hoursBeforeExpiry: hours, fireDate: fireDate)
        }
        .sorted { $0.fireDate < $1.fireDate }
    }
}
