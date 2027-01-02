//
//  AppIDSlotTracker.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import KagiStoreKit

/// The free-account App ID budget, kept on this device.
///
/// Apple lets a free Apple ID register ten App IDs and holds each one for seven
/// days, so the number that matters before a signing attempt is "how many are
/// still held, and when does the next one come back". The portal is the
/// authority on that; this tracker is the local best answer, built from the
/// bundle identifiers this install has actually signed, with the first-seen time
/// standing in for the registration time.
///
/// It is deliberately explicit about being an estimate: a bundle seen here but
/// never registered, or registered from another device, moves the real number.
/// `AppIDSlotReport.summary` already says so in words the screen shows as-is.
///
/// The type is `Sendable` and lock-protected rather than `@MainActor`: a view's
/// stored properties are initialised outside the actor, and reading a
/// main-actor singleton from there does not compile under strict concurrency.
final class AppIDSlotTracker: @unchecked Sendable {
    /// One ledger, because two screens would otherwise disagree about the count.
    static let shared = AppIDSlotTracker()

    private static let defaultsKey = "KagiStore.appIDSlotLedger"
    private let lock = NSLock()
    private let defaults: UserDefaults
    private var cached: AppIDSlotLedger

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.defaultsKey),
            let decoded = try? JSONDecoder().decode(AppIDSlotLedger.self, from: data)
        {
            self.cached = decoded
        } else {
            self.cached = AppIDSlotLedger()
        }
    }

    /// Records every identifier it has not seen before, then drops slots whose
    /// seven days are up.
    ///
    /// Called from a screen's `.task`, not from `body`: it writes defaults.
    func ingest(bundleIdentifiers: [String], at date: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }
        var updated = cached
        updated.prune(now: date)
        for identifier in Set(bundleIdentifiers).sorted() {
            let appID = PortalAppID(
                resourceID: identifier,
                identifier: identifier,
                name: identifier,
                platform: "ios")
            updated.record(appID, at: date)
        }
        guard updated != cached else { return }
        cached = updated
        if let data = try? JSONEncoder().encode(updated) {
            defaults.set(data, forKey: Self.defaultsKey)
        }
    }

    /// The slots the ledger believes are held.
    func report(at now: Date = Date()) -> AppIDSlotReport {
        lock.lock()
        defer { lock.unlock() }
        let appIDs = cached.registrations.map { registration in
            PortalAppID(
                resourceID: registration.resourceID,
                identifier: registration.identifier,
                name: registration.identifier,
                platform: "ios")
        }
        return AppIDSlotBudget.evaluate(appIDs: appIDs, ledger: cached, at: now)
    }

    func reset() {
        lock.lock()
        defer { lock.unlock() }
        cached = AppIDSlotLedger()
        defaults.removeObject(forKey: Self.defaultsKey)
    }
}
