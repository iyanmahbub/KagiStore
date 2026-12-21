import Foundation

/// Expiry math for sideloaded apps.
///
/// Free Apple IDs issue provisioning profiles that last seven days; paid
/// accounts last a year. Everything about "when does this expire" and "should
/// we refresh now" lives here so the library, the scheduler, and the UI all
/// agree.
public enum ExpiryCalculator {
    /// The lifetime of a profile issued to a free Apple ID, in days.
    public static let freeAccountLifetimeDays = 7

    /// The earliest moment an app installed at `installDate` with a
    /// `lifetimeDays`-long profile stops being valid.
    public static func expiryDate(installDate: Date,
                                  lifetimeDays: Int = freeAccountLifetimeDays,
                                  calendar: Calendar = .current) -> Date {
        calendar.date(byAdding: .day, value: lifetimeDays, to: installDate) ?? installDate
    }

    /// Whole days remaining until `date`, never negative.
    public static func daysRemaining(until date: Date, now: Date = Date(),
                                     calendar: Calendar = .current) -> Int {
        let start = calendar.startOfDay(for: now)
        let end = calendar.startOfDay(for: date)
        return max(0, calendar.dateComponents([.day], from: start, to: end).day ?? 0)
    }

    /// A coarse health state used by the library and the widgets.
    public enum Health: String, Codable, Sendable {
        case valid
        case expiringSoon
        case expired
    }

    /// Classifies an expiry date. "Soon" means three days or less — early
    /// enough that a scheduled refresh has a chance to run several times.
    public static func health(for expiry: Date, now: Date = Date(),
                              soonThresholdDays: Int = 3,
                              calendar: Calendar = .current) -> Health {
        if expiry <= now { return .expired }
        if daysRemaining(until: expiry, now: now, calendar: calendar) <= soonThresholdDays {
            return .expiringSoon
        }
        return .valid
    }

    /// Whether a refresh should be attempted for an entry at `now`.
    ///
    /// The window opens when the app enters "expiring soon" and stays open
    /// until expiry; after expiry the refresh path becomes a re-sign instead
    /// of a profile renewal, which callers handle separately.
    public static func shouldRefresh(expiry: Date, now: Date = Date(),
                                     soonThresholdDays: Int = 3,
                                     calendar: Calendar = .current) -> Bool {
        switch health(for: expiry, now: now, soonThresholdDays: soonThresholdDays,
                      calendar: calendar) {
        case .expiringSoon:
            return true
        case .expired:
            return true
        case .valid:
            return false
        }
    }

    /// The delay until the next moment `shouldRefresh` becomes true, used by
    /// the background scheduler. A profile already inside the refresh window
    /// reports zero — wake immediately — and only a profile whose window has
    /// not opened yet reports a future delay.
    public static func nextRefreshDelay(expiry: Date, now: Date = Date(),
                                        soonThresholdDays: Int = 3,
                                        calendar: Calendar = .current) -> TimeInterval? {
        if shouldRefresh(expiry: expiry, now: now, soonThresholdDays: soonThresholdDays,
                         calendar: calendar) {
            return 0
        }
        let openDate = calendar.date(
            byAdding: .day, value: -soonThresholdDays, to: expiry) ?? expiry
        return max(60, openDate.timeIntervalSince(now))
    }
}
