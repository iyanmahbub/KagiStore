// Copyright (c) KagiStore. All rights reserved.

import BackgroundTasks
import Foundation

private final class BackgroundRefreshTaskBox: @unchecked Sendable {
    let task: BGAppRefreshTask

    init(_ task: BGAppRefreshTask) {
        self.task = task
    }
}

/// Registers a background refresh task and keeps its next opportunity scheduled.
@MainActor
public final class AutoRefreshScheduler {
    static let enabledPreferenceKey = "autoRefreshEnabled"
    static let renewalWindowPreferenceKey = "autoRefreshWindowDays"
    static let intervalPreferenceKey = "autoRefreshIntervalHours"
    static let lastRefreshPreferenceKey = "autoRefreshLastRefreshedAt"
    static let defaultRenewalWindowDays = 7
    static let defaultIntervalHours = 24
    private static let secondsPerHour: TimeInterval = 60 * 60
    private static var registeredTaskIdentifiers = Set<String>()

    static var renewalWindow: TimeInterval {
        let days = UserDefaults.standard.object(forKey: renewalWindowPreferenceKey) as? Int
            ?? defaultRenewalWindowDays
        return renewalWindow(days: days)
    }

    public static func renewalWindow(days: Int) -> TimeInterval {
        TimeInterval(min(max(days, 1), 30)) * 24 * secondsPerHour
    }

    private var requestedRefreshInterval: TimeInterval {
        let hours = defaults.object(forKey: Self.intervalPreferenceKey) as? Int ?? Self.defaultIntervalHours
        return TimeInterval(min(max(hours, 6), 48)) * Self.secondsPerHour
    }

    private let identifier: String
    private let defaults: UserDefaults
    private let refreshOperation: @MainActor @Sendable () async throws -> Void

    init(
        identifier: String,
        defaults: UserDefaults = .standard,
        refreshOperation: @escaping @MainActor @Sendable () async throws -> Void
    ) {
        self.identifier = identifier
        self.defaults = defaults
        self.refreshOperation = refreshOperation
        guard Self.registeredTaskIdentifiers.insert(identifier).inserted else { return }
        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: identifier,
            using: nil
        ) { @Sendable [weak self] task in
            guard let refreshTask = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            let refreshTaskBox = BackgroundRefreshTaskBox(refreshTask)
            Task { @MainActor [weak self, refreshTaskBox] in
                await self?.handle(refreshTaskBox.task)
            }
        }
    }

    var isEnabled: Bool {
        let refreshEnabled = defaults.object(forKey: Self.enabledPreferenceKey) as? Bool ?? true
        let keepSigned = defaults.object(forKey: "keepAppsSigned") as? Bool ?? true
        return refreshEnabled && keepSigned
    }

    func setEnabled(_ enabled: Bool) {
        defaults.set(enabled, forKey: Self.enabledPreferenceKey)
        updateSchedulingState()
    }

    func updateSchedulingState() {
        if isEnabled {
            schedule()
        } else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
        }
    }

    /// Re-evaluates eligibility on foreground entry and schedules the next system refresh.
    func checkForegroundSchedule() {
        schedule()
    }

    func schedule() {
        guard isEnabled else { return }
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: requestedRefreshInterval)
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            // The system can reject a request when one is already pending or the app is throttled.
        }
    }

    func refreshNow() async throws {
        try await refreshOperation()
        defaults.set(Date().timeIntervalSince1970, forKey: Self.lastRefreshPreferenceKey)
        if isEnabled { schedule() }
    }

    private func handle(_ task: BGAppRefreshTask) async {
        schedule()
        let refreshTask = Task { @MainActor [refreshOperation] in
            try await refreshOperation()
        }
        task.expirationHandler = { @Sendable in
            refreshTask.cancel()
        }
        do {
            try await refreshTask.value
            defaults.set(Date().timeIntervalSince1970, forKey: Self.lastRefreshPreferenceKey)
            task.setTaskCompleted(success: true)
        } catch {
            task.setTaskCompleted(success: false)
        }
    }
}
