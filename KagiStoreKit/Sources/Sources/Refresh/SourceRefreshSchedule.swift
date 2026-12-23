//
//  SourceRefreshSchedule.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Foreground refresh cadence for a source, evaluated against its most recent
/// check (including a failed check) so offline sources do not retry on every
/// SwiftUI activation.
public enum SourceRefreshSchedule {
    /// Returns whether the source should be checked at `now` under `policy`.
    /// A future `lastChecked` value is treated as not due to avoid refresh loops
    /// after a device clock correction.
    public static func isDue(
        policy: StoreConfiguration.RefreshPolicy,
        lastChecked: Date?,
        now: Date = Date()
    ) -> Bool {
        let interval: TimeInterval
        switch policy {
        case .manual:
            return false
        case .automatic:
            interval = 24 * 60 * 60
        case .aggressive:
            interval = 15 * 60
        }
        guard let lastChecked else { return true }
        let elapsed = now.timeIntervalSince(lastChecked)
        return elapsed >= interval
    }
}
