//
//  ExpiryNotificationScheduler.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import KagiStoreKit
import UserNotifications

/// Posts the local reminders the expiry plan asks for.
///
/// This type only talks to `UNUserNotificationCenter`: what to remind about, when,
/// and under which identifier is decided by `ExpiryReminderPlan` in KagiStoreKit,
/// which is pure and mirrored by a Python test. Two rules survive from Batch 3 and
/// still hold here:
///
/// - **A refusal is not a failure to hide.** If notification permission is
///   denied, `reschedule` reports `.notAuthorized` and posts nothing; it does not
///   pretend reminders are queued.
/// - **Scheduling is idempotent.** Requests carry the plan's stable identifiers,
///   stale ones are removed by prefix, and the ledger keeps an already-delivered
///   reminder from being posted again after a refresh.
@MainActor
final class ExpiryNotificationScheduler {
    /// What one scheduling pass did.
    enum Outcome: Equatable {
        /// Nothing was due.
        case nothingDue
        /// Reminders are queued; the count is what was newly added.
        case scheduled(Int)
        /// The user has not allowed notifications (or has not been asked yet and
        /// the prompt could not be shown, e.g. in a background task).
        case notAuthorized
        /// The plan is disabled in Settings.
        case disabled
    }

    static let shared = ExpiryNotificationScheduler()

    /// Where the delivered-reminder ledger lives.
    static let ledgerDefaultsKey = "expiry-reminder-ledger"
    /// Where the chosen lead times live, as raw `LeadTime` values.
    static let leadTimesDefaultsKey = "expiry-reminder-lead-times"

    private let center: UNUserNotificationCenter
    private let defaults: UserDefaults
    private let clock: () -> Date

    init(
        center: UNUserNotificationCenter = .current(),
        defaults: UserDefaults = .standard,
        clock: @escaping () -> Date = Date.init
    ) {
        self.center = center
        self.defaults = defaults
        self.clock = clock
    }

    /// The plan the user configured, defaulting to three days and one day.
    var configuredPlan: ExpiryReminderPlan {
        guard let raw = defaults.stringArray(forKey: Self.leadTimesDefaultsKey) else {
            return .standard
        }
        let leads = raw.compactMap(ExpiryReminderPlan.LeadTime.init(rawValue:))
        // An empty selection is "off", not "the default": the user turned it off.
        return ExpiryReminderPlan(leadTimes: leads)
    }

    func setLeadTimes(_ leadTimes: [ExpiryReminderPlan.LeadTime]) {
        if leadTimes.isEmpty {
            defaults.set([String](), forKey: Self.leadTimesDefaultsKey)
            return
        }
        defaults.set(leadTimes.map(\.rawValue), forKey: Self.leadTimesDefaultsKey)
    }

    /// Asks for permission if this is the first pass.
    ///
    /// `false` when the user said no; the caller reports it rather than silently
    /// scheduling into a void.
    @discardableResult
    func requestAuthorizationIfNeeded() async -> Bool {
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            return true
        case .denied:
            return false
        case .notDetermined:
            return (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        @unknown default:
            return false
        }
    }

    /// Rebuilds the queue from the current expiry entries.
    ///
    /// Stale requests (an app uninstalled, a profile renewed to a new date) are
    /// removed by prefix, because the identifier encodes the expiry instant: a
    /// renewed profile produces a *new* identifier and the old one would
    /// otherwise fire for a date that no longer exists.
    @discardableResult
    func reschedule(
        entries: [ExpirySnapshot.Entry],
        plan: ExpiryReminderPlan? = nil,
        now: Date? = nil
    ) async -> Outcome {
        let instant = now ?? clock()
        let plan = plan ?? configuredPlan
        guard plan.isEnabled else {
            await removeAll()
            return .disabled
        }
        let reminders = plan.reminders(for: entries, at: instant)
        await removeStale(keeping: Set(reminders.map(\.id)))
        guard !reminders.isEmpty else { return .nothingDue }
        guard await requestAuthorizationIfNeeded() else { return .notAuthorized }

        var ledger = loadLedger()
        ledger.prune(before: instant.addingTimeInterval(-8 * 24 * 60 * 60))
        let fresh = ledger.undelivered(reminders)
        for reminder in fresh {
            let content = UNMutableNotificationContent()
            content.title = reminder.title
            content.body = reminder.body
            content.sound = .default
            content.userInfo = [
                "bundleIdentifier": reminder.bundleIdentifier,
                "expiresAt": reminder.expiresAt.timeIntervalSince1970,
            ]
            let components = Calendar.current.dateComponents(
                [.year, .month, .day, .hour, .minute], from: reminder.fireAt)
            let request = UNNotificationRequest(
                identifier: reminder.id,
                content: content,
                trigger: UNCalendarNotificationTrigger(dateMatching: components, repeats: false))
            try? await center.add(request)
        }
        saveLedger(ledger)
        return .scheduled(fresh.count)
    }

    /// Records that a reminder reached the user, so it is not posted again.
    func markDelivered(identifier: String, at instant: Date? = nil) {
        var ledger = loadLedger()
        ledger.markFired(identifier, at: instant ?? clock())
        saveLedger(ledger)
    }

    /// Forgets every reminder, e.g. when the user turns reminders off.
    func removeAll() async {
        let pending = await pendingIdentifiers()
        center.removePendingNotificationRequests(withIdentifiers: pending)
    }

    private func removeStale(keeping identifiers: Set<String>) async {
        let pending = await pendingIdentifiers()
        let stale = pending.filter { !identifiers.contains($0) }
        guard !stale.isEmpty else { return }
        center.removePendingNotificationRequests(withIdentifiers: stale)
    }

    private func pendingIdentifiers() async -> [String] {
        await center.pendingNotificationRequests()
            .map(\.identifier)
            .filter { $0.hasPrefix(ExpiryReminderPlan.identifierPrefix) }
    }

    private func loadLedger() -> ExpiryReminderLedger {
        guard let data = defaults.data(forKey: Self.ledgerDefaultsKey) else {
            return ExpiryReminderLedger()
        }
        return ExpiryReminderLedger.decoded(from: data)
    }

    private func saveLedger(_ ledger: ExpiryReminderLedger) {
        guard let data = try? ledger.encoded() else { return }
        defaults.set(data, forKey: Self.ledgerDefaultsKey)
    }
}

extension ExpirySnapshot.Entry {
    /// The rows a reminder plan needs, from the My Apps rows.
    static func from(statuses: [AppExpiryStatus]) -> [ExpirySnapshot.Entry] {
        statuses.map { status in
            ExpirySnapshot.Entry(
                bundleIdentifier: status.bundleIdentifier,
                name: status.name,
                expiresAt: status.expiresAt)
        }
    }
}
