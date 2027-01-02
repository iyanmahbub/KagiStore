//
//  ExpiryStatusModel.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Combine
import Foundation
import KagiStoreKit

/// One installed app's profile lifecycle, as "My Apps" shows it.
///
/// A free-account profile lasts seven days. The badge is therefore a countdown,
/// not a colour: it says how long is left, and the refresh row says what the
/// refresh can actually do about it — a profile-only renewal inside the window,
/// or a full re-sign once it has lapsed.
struct AppExpiryStatus: Identifiable, Equatable {
    /// How urgent the badge is. Ordered so a list can sort by the worst first.
    enum Urgency: Int, Comparable, Equatable {
        case healthy = 0
        case expiringSoon = 1
        case expired = 2

        static func < (lhs: Urgency, rhs: Urgency) -> Bool { lhs.rawValue < rhs.rawValue }

        var title: String {
            switch self {
            case .healthy: return "Active"
            case .expiringSoon: return "Expiring soon"
            case .expired: return "Expired"
            }
        }
    }

    let bundleIdentifier: String
    let name: String
    let expiresAt: Date

    var id: String { bundleIdentifier }

    /// The window inside which a renewal is worth starting.
    static let renewalWindow: TimeInterval = 24 * 60 * 60

    func urgency(at now: Date) -> Urgency {
        let remaining = expiresAt.timeIntervalSince(now)
        if remaining <= 0 { return .expired }
        if remaining <= Self.renewalWindow { return .expiringSoon }
        return .healthy
    }

    /// `3 d 4 h`, `5 h 12 m`, `42 m`, or `Expired`.
    func countdown(at now: Date) -> String {
        let remaining = expiresAt.timeIntervalSince(now)
        guard remaining > 0 else { return "Expired" }
        let total = Int(remaining)
        let days = total / 86_400
        let hours = (total % 86_400) / 3_600
        let minutes = (total % 3_600) / 60
        if days > 0 { return "\(days) d \(hours) h" }
        if hours > 0 { return "\(hours) h \(minutes) m" }
        return "\(max(1, minutes)) m"
    }

    /// What a refresh would attempt for this row right now.
    ///
    /// The profile-only path only works while the profile is still valid; once
    /// it has lapsed the app has to be signed again, so saying "refresh" would
    /// promise something the cheap path cannot deliver.
    func refreshPlan(at now: Date) -> RefreshIntent {
        let remaining = expiresAt.timeIntervalSince(now)
        if remaining <= 0 { return .fullResign }
        if remaining <= Self.renewalWindow { return .profileOnly }
        return .notNeeded
    }

    enum RefreshIntent: Equatable {
        case profileOnly
        case fullResign
        case notNeeded

        var title: String {
            switch self {
            case .profileOnly: return "Renew profile"
            case .fullResign: return "Sign again"
            case .notNeeded: return "Nothing to do yet"
            }
        }
    }
}

/// The My Apps header: how many apps are at risk and one button to renew them.
@MainActor
final class ExpiryStatusModel: ObservableObject {
    @Published private(set) var statuses: [AppExpiryStatus] = []
    @Published private(set) var lastRefreshSummary: String?
    @Published private(set) var isRefreshing = false

    /// Renews one profile; the app supplies the service and its evidence.
    typealias Renew = (AppExpiryStatus) async -> ProfileOnlyRefreshService.Outcome

    /// Re-queues local reminders for the rows now on screen.
    typealias ScheduleReminders = @MainActor ([ExpirySnapshot.Entry]) async -> Void

    private let renew: Renew
    private let scheduleReminders: ScheduleReminders
    private let clock: () -> Date

    init(
        clock: @escaping () -> Date = Date.init,
        renew: @escaping Renew = { _ in .refused(.sessionNotAuthenticated) },
        scheduleReminders: @escaping ScheduleReminders = { _ in }
    ) {
        self.clock = clock
        self.renew = renew
        self.scheduleReminders = scheduleReminders
    }

    func update(_ statuses: [AppExpiryStatus]) {
        self.statuses = statuses.sorted { lhs, rhs in
            let left = lhs.urgency(at: clock())
            let right = rhs.urgency(at: clock())
            return left == right ? lhs.expiresAt < rhs.expiresAt : left > right
        }
        let entries = ExpirySnapshot.Entry.from(statuses: self.statuses)
        Task { @MainActor in
            await scheduleReminders(entries)
        }
    }

    /// The reminders the current rows would post, for the Settings row that
    /// explains what the toggles do.
    func plannedReminders(plan: ExpiryReminderPlan = .standard) -> [ExpiryReminderPlan.Reminder] {
        plan.reminders(for: ExpirySnapshot.Entry.from(statuses: statuses), at: clock())
    }

    var expiringCount: Int {
        statuses.filter { $0.urgency(at: clock()) != .healthy }.count
    }

    /// Rows a "Refresh all" press would touch: everything that is not healthy.
    var refreshable: [AppExpiryStatus] {
        statuses.filter { $0.refreshPlan(at: clock()) != .notNeeded }
    }

    /// Renews every refreshable row, in expiry order, and reports honestly:
    /// a refusal for one app does not hide the renewals the others got.
    func refreshAll() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        var renewed = 0
        var refused: [String] = []
        for status in refreshable {
            let outcome = await renew(status)
            switch outcome {
            case .renewed:
                renewed += 1
            case .requiresFullSign, .refused, .failed:
                refused.append(status.name)
            }
        }
        if refused.isEmpty {
            lastRefreshSummary =
                renewed == 0
                ? "Nothing needed renewing." : "Renewed \(renewed) profile(s)."
        } else {
            lastRefreshSummary =
                "Renewed \(renewed); \(refused.count) need signing again: "
                + refused.joined(separator: ", ") + "."
        }
    }
}

/// Offload rows: archiving an app's data frees one of the three slots.
struct OffloadRow: Identifiable, Equatable {
    let status: AppExpiryStatus
    let archive: AppDataArchive?

    var id: String { status.bundleIdentifier }

    var stateText: String {
        guard let archive else { return "On this iPhone" }
        switch archive.state {
        case .offloaded: return "Offloaded — \(archive.sizeText)"
        case .reactivating: return "Restoring…"
        case .restored: return "Restored"
        case .failed: return "Restore failed — archive kept"
        }
    }

    /// Whether the row can free a slot right now.
    var canOffload: Bool { archive == nil || archive?.state == .failed }

    /// Whether a restore can be started.
    var canRestore: Bool {
        guard let archive else { return false }
        return archive.state == .offloaded || archive.state == .failed
    }
}
