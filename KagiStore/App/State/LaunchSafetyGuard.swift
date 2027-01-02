//
//  LaunchSafetyGuard.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Detects a launch that keeps dying, and answers with a smaller app instead of
/// the same crash.
///
/// iOS gives no "the last launch crashed" callback, but it does let an app leave
/// a note. This guard writes one timestamp per launch and keeps only the stamps
/// inside a five-second window: three launches inside that window means the
/// app has not survived five seconds three times running, which is a crash loop
/// by any practical definition.
///
/// A launch that reaches the end of the window calls `markHealthy()`, which
/// wipes the stamps — so an ordinary relaunch after a force-quit can never
/// accumulate its way into Safe Mode.
///
/// Safe Mode is not a fallback that pretends to work: it sets a flag the shell
/// reads to skip the startup pipelines that touch the network, the keychain and
/// the pasteboard, shows a banner that says so, and clears itself on the next
/// normal launch. Leaving Safe Mode early is one button, and it clears the
/// record rather than decrementing a counter.
/// `UserDefaults` is not `Sendable`, but it is documented as safe to use from any
/// thread, and this type only ever reads and writes through it. The conformance is
/// therefore honest rather than optimistic: every stored value here is either an
/// immutable key or that thread-safe reference.
struct LaunchSafetyGuard: @unchecked Sendable {
    /// Stamps newer than this many seconds are the only ones that count.
    static let window: TimeInterval = 5
    /// This many launches inside the window is a crash loop.
    static let launchLimit = 3

    static let stampsKey = "kagi.launch.stamps.v1"
    static let safeModeKey = "kagi.launch.safeMode"
    /// Why the last Safe Mode entry happened, for the banner's second line.
    static let safeModeReasonKey = "kagi.launch.safeModeReason"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// The stamps still inside the window, oldest first.
    func recentStamps(now: Date = .now) -> [TimeInterval] {
        Self.pruned(defaults.array(forKey: Self.stampsKey) as? [Double] ?? [], now: now)
    }

    /// True when this launch was already flagged as Safe Mode.
    var isSafeMode: Bool {
        defaults.bool(forKey: Self.safeModeKey)
    }

    var safeModeReason: String? {
        defaults.string(forKey: Self.safeModeReasonKey)
    }

    /// Records this launch. Returns `true` when the record just tripped into
    /// Safe Mode, which is the moment the shell should start the smaller app.
    @discardableResult
    func recordLaunch(now: Date = .now) -> Bool {
        var stamps = recentStamps(now: now)
        stamps.append(now.timeIntervalSince1970)

        guard stamps.count >= Self.launchLimit else {
            defaults.set(stamps, forKey: Self.stampsKey)
            return false
        }

        // Safe Mode is entered once, and the stamps are consumed so a crash
        // inside Safe Mode does not look like a fourth attempt at the same
        // failure.
        defaults.set([TimeInterval](), forKey: Self.stampsKey)
        defaults.set(true, forKey: Self.safeModeKey)
        defaults.set(
            "The app did not stay open for five seconds on three launches in a row.",
            forKey: Self.safeModeReasonKey)
        return true
    }

    /// The app has been alive past the window: the record is no longer evidence
    /// of a crash loop.
    func markHealthy() {
        defaults.set([TimeInterval](), forKey: Self.stampsKey)
    }

    /// Leaves Safe Mode now, and forgets why it was entered.
    func clearSafeMode() {
        defaults.set(false, forKey: Self.safeModeKey)
        defaults.removeObject(forKey: Self.safeModeReasonKey)
        defaults.set([TimeInterval](), forKey: Self.stampsKey)
    }

    static func pruned(_ stamps: [Double], now: Date = .now) -> [TimeInterval] {
        let cutoff = now.timeIntervalSince1970 - window
        return stamps.filter { $0 >= cutoff }.sorted()
    }
}
