//
//  AutomationCoordinator.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import SwiftUI
import UserNotifications
import KagiStoreKit

struct AutomationActionResult: Sendable {
    let succeeded: Bool
    let retryable: Bool
    let requiresUserAction: Bool
    let requiresSignIn: Bool
    let detail: String

    static func success(_ detail: String) -> AutomationActionResult {
        AutomationActionResult(
            succeeded: true, retryable: false, requiresUserAction: false,
            requiresSignIn: false, detail: detail)
    }

    static func failure(
        _ detail: String, retryable: Bool = true,
        requiresUserAction: Bool = false, requiresSignIn: Bool = false
    ) -> AutomationActionResult {
        AutomationActionResult(
            succeeded: false, retryable: retryable,
            requiresUserAction: requiresUserAction,
            requiresSignIn: requiresSignIn, detail: detail)
    }
}

/// One serial coordinator for foreground, background, App Intent and manual
/// automation. Rules and queue checkpoints are durable before work is started.
@MainActor
final class AutomationCoordinator: ObservableObject {
    typealias Runner = @MainActor (AutomationAction) async -> AutomationActionResult

    let store: AutomationStore
    @Published private(set) var isRunning = false
    @Published private(set) var activeAction: AutomationAction?
    @Published private(set) var lastSummary = "Automation has not run yet."
    @Published private(set) var revision: UInt64 = 0

    private let runner: Runner
    private var activeTask: Task<AutomationActionResult, Never>?
    private var cancellationRequested = false

    init(store: AutomationStore, runner: @escaping Runner) {
        self.store = store
        self.runner = runner
    }

    func load() throws {
        try store.load()
        revision &+= 1
    }

    func setEnabled(_ enabled: Bool, ruleID: UUID) throws {
        try store.setEnabled(enabled, for: ruleID)
        revision &+= 1
    }

    func addRule(_ rule: AutomationRule) throws {
        try store.upsert(rule)
        revision &+= 1
    }

    /// Explicit manual requests enter the same persistent single-flight queue,
    /// but use a temporary one-shot rule rather than changing recurring policy.
    func runManual(
        action: AutomationAction, title: String
    ) async -> [AutomationRunRecord] {
        guard !isRunning else {
            lastSummary = "Another automation is already running. The manual request was not queued."
            return []
        }
        do {
            _ = try store.enqueueManual(action: action, name: title)
        } catch {
            lastSummary = "The manual refresh could not be queued: \(error.localizedDescription)"
            return []
        }
        return await run(
            trigger: .appLaunch,
            excluding: [.refreshSources, .refreshDueSources, .refreshProfiles, .refreshApps])
    }

    func run(
        trigger: AutomationTrigger,
        excluding actions: Set<AutomationAction> = [],
        now: Date = Date()
    ) async -> [AutomationRunRecord] {
        guard !isRunning else { return [] }
        isRunning = true
        cancellationRequested = false
        defer {
            activeTask = nil
            isRunning = false
            activeAction = nil
            revision &+= 1
        }

        do {
            for rule in store.dueRules(for: trigger, at: now) where !actions.contains(rule.action) {
                _ = try store.enqueue(
                    rule: rule,
                    priority: rule.action == .refreshProfiles
                        ? 90
                        : rule.action == .refreshApps ? 80 : 50,
                    now: now)
            }
        } catch {
            lastSummary = "Automation could not persist its queue: \(error.localizedDescription)"
            return []
        }

        var completed: [AutomationRunRecord] = []
        var terminalMessage: String?
        while !Task.isCancelled && !cancellationRequested {
            let job: RefreshJob
            do {
                guard let next = try store.claimNext(now: Date()) else { break }
                job = next
            } catch {
                terminalMessage = "Automation queue could not be read: \(error.localizedDescription)"
                break
            }
            guard let rule = store.rules.first(where: { $0.id == job.ruleID }) else {
                // Orphaned jobs are cancelled by removing their queue entry.
                do { try store.discardOrphanedJob(jobID: job.id) } catch {}
                continue
            }
            activeAction = job.action
            let task = Task { await runner(job.action) }
            activeTask = task
            let result = await withTaskCancellationHandler {
                await task.value
            } onCancel: {
                task.cancel()
            }
            activeTask = nil
            let wasCancelled = cancellationRequested || Task.isCancelled
            do {
                try store.finish(
                    jobID: job.id, rule: rule,
                    succeeded: result.succeeded && !wasCancelled,
                    detail: wasCancelled ? "Automation was cancelled; unfinished work was not replayed blindly." : result.detail,
                    now: Date(),
                    retryable: result.retryable && !wasCancelled,
                    cancelled: wasCancelled,
                    requiresUserAction: result.requiresUserAction,
                    requiresSignIn: result.requiresSignIn)
                if let latest = store.history.last {
                    completed.append(latest)
                    await notifyIfNeeded(latest)
                }
                if !store.jobs.contains(where: { $0.ruleID == rule.id }),
                    rule.name.hasPrefix("Manual:")
                {
                    try? store.removeRule(rule.id)
                }
            } catch {
                terminalMessage = "Automation result could not be persisted. The job remains recoverable: \(error.localizedDescription)"
                break
            }
            if wasCancelled {
                terminalMessage = "Automation was cancelled. Pending work remains available for a later run."
                break
            }
        }
        let succeeded = completed.filter { $0.outcome == .succeeded }.count
        let failed = completed.filter { $0.outcome == .failed }.count
        let retrying = completed.filter { $0.outcome == .retryScheduled }.count
        if let terminalMessage {
            lastSummary = terminalMessage
        } else if cancellationRequested || Task.isCancelled {
            lastSummary = "Automation was cancelled. Pending work remains available for a later run."
        } else {
            lastSummary =
                completed.isEmpty
                ? "No automation was due."
                : "\(succeeded) succeeded, \(retrying) retry scheduled, \(failed) failed."
        }
        return completed
    }

    /// Coalesces one notification per rule and keeps the body free of
    /// account identifiers, credentials and raw server errors.
    private func notifyIfNeeded(_ record: AutomationRunRecord) async {
        let identifier = "kagistore.automation.\(record.ruleID.uuidString)"
        let center = UNUserNotificationCenter.current()
        if record.outcome == .succeeded {
            center.removePendingNotificationRequests(withIdentifiers: [identifier])
            center.removeDeliveredNotifications(withIdentifiers: [identifier])
            if record.action == .refreshApps {
                let profileIdentifiers = store.rules
                    .filter { $0.action == .refreshProfiles }
                    .map { "kagistore.automation.\($0.id.uuidString)" }
                center.removePendingNotificationRequests(withIdentifiers: profileIdentifiers)
                center.removeDeliveredNotifications(withIdentifiers: profileIdentifiers)
            }
            return
        }
        guard
            record.outcome == .failed
                || record.requiresUserAction == true
                || record.requiresSignIn == true
        else { return }
        let settings = await center.notificationSettings()
        guard
            settings.authorizationStatus == .authorized
                || settings.authorizationStatus == .provisional
                || settings.authorizationStatus == .ephemeral
        else { return }
        let content = UNMutableNotificationContent()
        content.title =
            record.requiresSignIn == true
            ? "KagiStore needs Apple sign-in"
            : record.requiresUserAction == true
                ? "KagiStore automation needs attention"
                : "KagiStore automation failed"
        content.body =
            record.requiresSignIn == true
            ? "\(record.ruleName) needs Apple account sign-in. Open Automation Center."
            : record.requiresUserAction == true
                ? "\(record.ruleName) needs review before it can continue. Open Automation Center."
                : "\(record.ruleName) could not finish. Open Automation Center for recovery details."
        content.sound = .default
        content.userInfo = ["automationRuleID": record.ruleID.uuidString]
        let request = UNNotificationRequest(
            identifier: identifier, content: content, trigger: nil)
        try? await center.add(request)
    }

    func cancelPending() {
        for job in store.jobs where job.state != .running {
            try? store.cancel(jobID: job.id)
            if let rule = store.rules.first(where: { $0.id == job.ruleID }),
                rule.name.hasPrefix("Manual:")
            {
                try? store.removeRule(rule.id)
            }
        }
        revision &+= 1
    }

    /// Cancels the current service task and removes queued work. The active
    /// checkpoint is recorded as cancelled, never replayed as a success.
    func cancelCurrentRun() {
        cancellationRequested = true
        activeTask?.cancel()
        cancelPending()
    }
}
