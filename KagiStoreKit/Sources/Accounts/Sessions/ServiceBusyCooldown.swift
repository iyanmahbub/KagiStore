//
//  ServiceBusyCooldown.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// The pause a service asks for when it answers "busy" rather than "no".
///
/// Apple's endpoints answer HTTP `503` when they are shedding load. Retrying a
/// busy endpoint is not merely useless, it is what keeps the shed in place, so
/// the answer is remembered for a fixed window and every caller is refused
/// before it sends anything. The window is what the UI counts down.
///
/// The pause is deliberately process-wide and shared: one busy portal is busy for
/// every screen that would ask it something, and two screens retrying in parallel
/// would defeat the point.
public actor ServiceBusyCooldown {
    public static let shared = ServiceBusyCooldown()

    /// Ten minutes, the window Apple's own clients back off for.
    public static let defaultDuration: TimeInterval = 10 * 60
    /// The longest `Retry-After` this build will honour; a server cannot pin the
    /// app shut for a day by answering a header.
    public static let maximumHonouredDelay: TimeInterval = 60 * 60

    private let defaultDuration: TimeInterval
    private var pausedUntil: Date?

    public init(defaultDuration: TimeInterval = ServiceBusyCooldown.defaultDuration) {
        self.defaultDuration = max(1, defaultDuration)
    }

    /// Records a pause and returns its deadline.
    ///
    /// - Parameter requested: the service's own `Retry-After`, when it sent one.
    ///   It is clamped to `maximumHonouredDelay`; an absent or non-positive value
    ///   falls back to the default window.
    @discardableResult
    public func pause(requested: TimeInterval? = nil, now: Date = .now) -> Date {
        let duration = Self.effectiveDuration(requested: requested, fallback: defaultDuration)
        // Never shorten a pause a previous answer established.
        let candidate = now.addingTimeInterval(duration)
        let deadline = max(pausedUntil ?? .distantPast, candidate)
        pausedUntil = deadline
        return deadline
    }

    /// The remaining pause in seconds, or zero.
    public func remaining(now: Date = .now) -> TimeInterval {
        guard let pausedUntil else { return 0 }
        let remaining = pausedUntil.timeIntervalSince(now)
        if remaining <= 0 {
            self.pausedUntil = nil
            return 0
        }
        return remaining
    }

    /// The deadline, when one is still in force.
    public func deadline(now: Date = .now) -> Date? {
        remaining(now: now) > 0 ? pausedUntil : nil
    }

    /// Whether a caller may ask the service anything right now.
    public func canAttempt(now: Date = .now) -> Bool {
        remaining(now: now) == 0
    }

    /// Clears the pause, after a call the service accepted.
    public func resume() {
        pausedUntil = nil
    }

    /// Parses a `Retry-After` header, which is either seconds or an HTTP date.
    public static func retryAfterSeconds(from headerValue: String?, now: Date = .now) -> TimeInterval? {
        guard let headerValue else { return nil }
        let trimmed = headerValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let seconds = TimeInterval(trimmed) { return seconds > 0 ? seconds : nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        guard let date = formatter.date(from: trimmed) else { return nil }
        let seconds = date.timeIntervalSince(now)
        return seconds > 0 ? seconds : nil
    }

    private static func effectiveDuration(requested: TimeInterval?, fallback: TimeInterval) -> TimeInterval {
        guard let requested, requested > 0 else { return fallback }
        return min(requested, maximumHonouredDelay)
    }
}
