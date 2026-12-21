//
//  BackgroundTaskBudget.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Pure accounting for a background execution budget.
///
/// This type computes nothing the operating system already knows — it
/// only answers "how much time is left" from a deadline the app was
/// given, so callers can decide whether one more unit of work fits
/// before requesting or ending a task.
public struct BackgroundTaskBudget: Sendable, Equatable {
    public let totalSeconds: TimeInterval
    public let expiresAt: Date

    public init(totalSeconds: TimeInterval, now: Date = Date()) {
        precondition(totalSeconds > 0, "budget must be positive")
        self.totalSeconds = totalSeconds
        self.expiresAt = now.addingTimeInterval(totalSeconds)
    }

    public func remaining(at date: Date = Date()) -> TimeInterval {
        max(0, expiresAt.timeIntervalSince(date))
    }

    public func isExpired(at date: Date = Date()) -> Bool {
        remaining(at: date) <= 0
    }

    /// Whether a unit of work estimated at `workSeconds` still fits
    /// before the deadline.
    public func allows(
        workEstimate: TimeInterval,
        at date: Date = Date()
    ) -> Bool {
        workEstimate >= 0 && workEstimate <= remaining(at: date)
    }
}
