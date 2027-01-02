//
//  AutomationPolicy.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// User-controlled conditions that may start a KagiStore automation.
public enum AutomationTrigger: String, Codable, Sendable, CaseIterable, Hashable {
    case appLaunch
    case foreground
    case scheduled
    case sourceRefreshDue
    case profileExpiry
}

/// Actions are deliberately limited to operations that already have a verified
/// application service. Automation never silently authorizes signing or install.
public enum AutomationAction: String, Codable, Sendable, CaseIterable, Hashable {
    case refreshSources
    case refreshDueSources
    case refreshProfiles
    /// Full re-sign and authenticated reinstall, explicitly opt-in.
    case refreshApps
}

/// A persisted automation rule. Minimum intervals prevent repeated foreground
/// events and background-task relaunches from producing duplicate work.
public struct AutomationRule: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public var name: String
    public var trigger: AutomationTrigger
    public var action: AutomationAction
    public var isEnabled: Bool
    public var minimumInterval: TimeInterval
    public var lastRunAt: Date?
    public var nextRunAt: Date?
    public var failureCount: Int
    public var lastOutcome: AutomationRunOutcome?

    public init(
        id: UUID = UUID(), name: String, trigger: AutomationTrigger,
        action: AutomationAction, isEnabled: Bool = true,
        minimumInterval: TimeInterval, lastRunAt: Date? = nil,
        nextRunAt: Date? = nil, failureCount: Int = 0,
        lastOutcome: AutomationRunOutcome? = nil
    ) {
        self.id = id
        self.name = String(name.prefix(80))
        self.trigger = trigger
        self.action = action
        self.isEnabled = isEnabled
        self.minimumInterval = min(max(minimumInterval, 15 * 60), 30 * 24 * 60 * 60)
        self.lastRunAt = lastRunAt
        self.nextRunAt = nextRunAt
        self.failureCount = min(max(failureCount, 0), 16)
        self.lastOutcome = lastOutcome
    }

    public func isDue(for event: AutomationTrigger, at date: Date = Date()) -> Bool {
        guard isEnabled, trigger == event else { return false }
        if let nextRunAt, nextRunAt > date { return false }
        if let lastRunAt, date.timeIntervalSince(lastRunAt) < minimumInterval { return false }
        return true
    }
}

public enum AutomationRunOutcome: String, Codable, Sendable, Equatable {
    case succeeded
    case failed
    case cancelled
    case skipped
    case retryScheduled
}

/// Durable audit entry; details must never contain credentials or request bodies.
public struct AutomationRunRecord: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public let ruleID: UUID
    public let ruleName: String
    public let action: AutomationAction
    public let outcome: AutomationRunOutcome
    public let startedAt: Date
    public let finishedAt: Date
    public let attempt: Int
    public let requiresUserAction: Bool?
    public let requiresSignIn: Bool?
    public let detail: String

    public init(
        id: UUID = UUID(), ruleID: UUID, ruleName: String,
        action: AutomationAction, outcome: AutomationRunOutcome,
        startedAt: Date, finishedAt: Date, attempt: Int = 1,
        requiresUserAction: Bool? = nil, requiresSignIn: Bool? = nil,
        detail: String
    ) {
        self.id = id
        self.ruleID = ruleID
        self.ruleName = String(ruleName.prefix(80))
        self.action = action
        self.outcome = outcome
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.attempt = min(max(attempt, 1), 16)
        self.requiresUserAction = requiresUserAction
        self.requiresSignIn = requiresSignIn
        self.detail = String(detail.prefix(1_000))
    }
}

/// One queued unit of refresh work. The queue serializes jobs so two triggers
/// cannot refresh the same account or app concurrently.
public struct RefreshJob: Codable, Sendable, Equatable, Identifiable {
    public enum State: String, Codable, Sendable, Equatable {
        case queued
        case running
        case retryWaiting
    }

    public let id: UUID
    public let ruleID: UUID
    public let action: AutomationAction
    public let priority: Int
    public let createdAt: Date
    public var nextAttemptAt: Date
    public var attempt: Int
    public var state: State

    public init(
        id: UUID = UUID(), ruleID: UUID, action: AutomationAction,
        priority: Int, createdAt: Date = Date(), nextAttemptAt: Date = Date(),
        attempt: Int = 0, state: State = .queued
    ) {
        self.id = id
        self.ruleID = ruleID
        self.action = action
        self.priority = min(max(priority, 0), 100)
        self.createdAt = createdAt
        self.nextAttemptAt = nextAttemptAt
        self.attempt = min(max(attempt, 0), 16)
        self.state = state
    }
}

/// Bounded, atomic persistence for rules, queue checkpoints and execution history.
public final class AutomationStore: @unchecked Sendable {
    public enum StoreError: Error, Equatable {
        case unreadable
        case oversized
        case invalidState
        case persistenceFailed
        case missingJob
    }

    private struct State: Codable {
        var schemaVersion = 1
        var rules: [AutomationRule] = []
        var jobs: [RefreshJob] = []
        var history: [AutomationRunRecord] = []
    }

    private let lock = NSLock()
    private let fileURL: URL
    private var state = State()
    private var loaded = false
    private var loadSucceeded = false
    private var lastError: StoreError?

    public static let maximumRules = 64
    public static let maximumJobs = 128
    public static let maximumHistory = 500
    public static let maximumFileBytes = 1_048_576
    public static let maximumAttempts = 5

    public init(fileURL: URL) {
        self.fileURL = fileURL.standardizedFileURL
    }

    public var persistenceError: StoreError? { lock.withLock { lastError } }
    public var rules: [AutomationRule] { lock.withLock { state.rules } }
    public var jobs: [RefreshJob] { lock.withLock { state.jobs } }
    public var history: [AutomationRunRecord] { lock.withLock { state.history } }

    public func load(now: Date = Date()) throws {
        try lock.withLock {
            if loaded {
                guard loadSucceeded else { throw lastError ?? StoreError.unreadable }
                return
            }
            // Do not mark the store loaded until decoding and the recovery checkpoint
            // have both been persisted. A transient filesystem failure must be retryable.
            state = State()
            if FileManager.default.fileExists(atPath: fileURL.path) {
                let values: URLResourceValues
                do {
                    values = try fileURL.resourceValues(
                        forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                } catch {
                    lastError = .unreadable
                    throw StoreError.unreadable
                }
                guard values.isRegularFile == true, values.isSymbolicLink != true else {
                    lastError = .invalidState
                    throw StoreError.invalidState
                }
                guard let size = values.fileSize, size <= Self.maximumFileBytes else {
                    lastError = .oversized
                    throw StoreError.oversized
                }
                do {
                    let decoded = try JSONDecoder().decode(State.self, from: Data(contentsOf: fileURL))
                    guard decoded.schemaVersion == 1,
                        decoded.rules.count <= Self.maximumRules,
                        decoded.jobs.count <= Self.maximumJobs,
                        decoded.history.count <= Self.maximumHistory,
                        Set(decoded.rules.map(\.id)).count == decoded.rules.count,
                        Set(decoded.jobs.map(\.id)).count == decoded.jobs.count,
                        decoded.rules.allSatisfy({
                            !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                && $0.name.utf8.count <= 80
                                && (900...30 * 24 * 60 * 60).contains($0.minimumInterval)
                                && (0...16).contains($0.failureCount)
                        }),
                        decoded.jobs.allSatisfy({
                            (0...100).contains($0.priority)
                                && (0...Self.maximumAttempts).contains($0.attempt)
                        }),
                        decoded.history.allSatisfy({
                            $0.ruleName.utf8.count <= 80 && $0.detail.utf8.count <= 1_000
                                && (1...Self.maximumAttempts).contains($0.attempt)
                        })
                    else { throw StoreError.invalidState }
                    state = decoded
                } catch let error as StoreError {
                    lastError = error
                    throw error
                } catch {
                    lastError = .unreadable
                    throw StoreError.unreadable
                }
            }
            if state.rules.isEmpty {
                state.rules = Self.defaultRules(now: now)
            }
            // A process may have ended while a job was running. Requeue it with
            // a bounded retry delay instead of replaying it immediately.
            let exhausted = state.jobs.filter {
                $0.state == .running && $0.attempt >= Self.maximumAttempts
            }
            for job in exhausted {
                if let rule = state.rules.first(where: { $0.id == job.ruleID }) {
                    state.history.append(
                        AutomationRunRecord(
                            ruleID: rule.id, ruleName: rule.name, action: job.action,
                            outcome: .failed, startedAt: job.createdAt, finishedAt: now,
                            attempt: job.attempt,
                            detail: "The previous process ended during this job and its retry budget was exhausted."))
                }
            }
            let exhaustedIDs = Set(exhausted.map(\.id))
            state.jobs.removeAll { exhaustedIDs.contains($0.id) }
            state.history = Array(state.history.suffix(Self.maximumHistory))
            for index in state.jobs.indices where state.jobs[index].state == .running {
                state.jobs[index].state = .retryWaiting
                state.jobs[index].attempt += 1
                state.jobs[index].nextAttemptAt = now.addingTimeInterval(Self.backoff(for: state.jobs[index].attempt))
            }
            try persistLocked()
            loaded = true
            loadSucceeded = true
        }
    }

    @discardableResult
    public func upsert(_ rule: AutomationRule) throws -> Bool {
        try lock.withLock {
            try ensureLoaded()
            let previousState = state
            let cleanName = rule.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanName.isEmpty,
                rule.name.utf8.count <= 80,
                (900...30 * 24 * 60 * 60).contains(rule.minimumInterval),
                (0...16).contains(rule.failureCount),
                state.rules.count <= Self.maximumRules
            else { throw StoreError.invalidState }
            if let index = state.rules.firstIndex(where: { $0.id == rule.id }) {
                state.rules[index] = rule
            } else {
                guard state.rules.count < Self.maximumRules else { throw StoreError.invalidState }
                state.rules.append(rule)
            }
            try persistMutationLocked(previousState: previousState)
            return true
        }
    }

    public func setEnabled(_ enabled: Bool, for id: UUID) throws {
        try lock.withLock {
            try ensureLoaded()
            let previousState = state
            guard let index = state.rules.firstIndex(where: { $0.id == id }) else { throw StoreError.invalidState }
            state.rules[index].isEnabled = enabled
            try persistMutationLocked(previousState: previousState)
        }
    }

    public func dueRules(for trigger: AutomationTrigger, at date: Date = Date()) -> [AutomationRule] {
        lock.withLock {
            state.rules.filter { $0.isDue(for: trigger, at: date) }
                .sorted { $0.minimumInterval < $1.minimumInterval }
        }
    }

    /// Dedupe by rule/action and persist before a worker may start.
    @discardableResult
    public func enqueue(rule: AutomationRule, priority: Int = 50, now: Date = Date()) throws -> UUID? {
        try lock.withLock {
            try ensureLoaded()
            let previousState = state
            if let existing = state.jobs.first(where: { $0.ruleID == rule.id && $0.action == rule.action }) {
                return existing.id
            }
            guard state.jobs.count < Self.maximumJobs else { throw StoreError.invalidState }
            let job = RefreshJob(ruleID: rule.id, action: rule.action, priority: priority, createdAt: now, nextAttemptAt: now)
            state.jobs.append(job)
            try persistMutationLocked(previousState: previousState)
            return job.id
        }
    }

    /// Adds an explicitly requested one-shot job to the same serial queue.
    /// Its disabled temporary rule survives a process interruption and is
    /// removed after completion; it never becomes a recurring automation.
    @discardableResult
    public func enqueueManual(
        action: AutomationAction, name: String, now: Date = Date()
    ) throws -> UUID {
        try lock.withLock {
            try ensureLoaded()
            let previousState = state
            if let index = state.jobs.firstIndex(where: {
                $0.action == action && $0.state != .running
            }) {
                let existing = state.jobs[index]
                state.jobs[index] = RefreshJob(
                    id: existing.id, ruleID: existing.ruleID,
                    action: existing.action, priority: 100,
                    createdAt: existing.createdAt, nextAttemptAt: now,
                    attempt: existing.attempt, state: .queued)
                try persistMutationLocked(previousState: previousState)
                return existing.id
            }
            guard state.rules.count < Self.maximumRules,
                state.jobs.count < Self.maximumJobs
            else { throw StoreError.invalidState }
            let rule = AutomationRule(
                name: "Manual: " + String(name.prefix(70)),
                trigger: .appLaunch, action: action, isEnabled: false,
                minimumInterval: 15 * 60)
            let job = RefreshJob(
                ruleID: rule.id, action: action, priority: 100,
                createdAt: now, nextAttemptAt: now)
            state.rules.append(rule)
            state.jobs.append(job)
            try persistMutationLocked(previousState: previousState)
            return job.id
        }
    }

    /// Removes a completed one-shot rule after its history record is durable.
    public func removeRule(_ id: UUID) throws {
        try lock.withLock {
            try ensureLoaded()
            let previousState = state
            guard !state.jobs.contains(where: { $0.ruleID == id }) else {
                throw StoreError.invalidState
            }
            state.rules.removeAll { $0.id == id }
            try persistMutationLocked(previousState: previousState)
        }
    }

    /// Claims exactly one due job. A running job blocks all other claims.
    public func claimNext(now: Date = Date()) throws -> RefreshJob? {
        try lock.withLock {
            try ensureLoaded()
            let previousState = state
            guard !state.jobs.contains(where: { $0.state == .running }) else { return nil }
            guard
                let index = state.jobs.indices
                    .filter({ state.jobs[$0].nextAttemptAt <= now && state.jobs[$0].state != .running })
                    .sorted(by: {
                        if state.jobs[$0].priority != state.jobs[$1].priority {
                            return state.jobs[$0].priority > state.jobs[$1].priority
                        }
                        return state.jobs[$0].createdAt < state.jobs[$1].createdAt
                    }).first
            else { return nil }
            state.jobs[index].state = .running
            state.jobs[index].attempt += 1
            try persistMutationLocked(previousState: previousState)
            return state.jobs[index]
        }
    }

    /// Completes or schedules a bounded exponential retry. Failure records are
    /// durable and never hide a user-action-required sign-in/2FA condition.
    public func finish(
        jobID: UUID, rule: AutomationRule, succeeded: Bool,
        detail: String, now: Date = Date(), retryable: Bool = true,
        cancelled: Bool = false, requiresUserAction: Bool = false,
        requiresSignIn: Bool = false
    ) throws {
        try lock.withLock {
            try ensureLoaded()
            let previousState = state
            guard let index = state.jobs.firstIndex(where: { $0.id == jobID && $0.state == .running }) else {
                throw StoreError.missingJob
            }
            let job = state.jobs[index]
            let retry = !cancelled && !succeeded && retryable && job.attempt < Self.maximumAttempts
            let outcome: AutomationRunOutcome =
                cancelled
                ? .cancelled : succeeded ? .succeeded : (retry ? .retryScheduled : .failed)
            let finished = now
            state.history.append(
                AutomationRunRecord(
                    ruleID: rule.id, ruleName: rule.name, action: rule.action,
                    outcome: outcome, startedAt: job.createdAt, finishedAt: finished,
                    attempt: job.attempt, requiresUserAction: requiresUserAction,
                    requiresSignIn: requiresSignIn, detail: detail))
            state.history = Array(state.history.suffix(Self.maximumHistory))
            if retry {
                state.jobs[index].state = .retryWaiting
                state.jobs[index].nextAttemptAt = now.addingTimeInterval(Self.backoff(for: job.attempt))
            } else {
                state.jobs.remove(at: index)
            }
            if let ruleIndex = state.rules.firstIndex(where: { $0.id == rule.id }) {
                state.rules[ruleIndex].lastRunAt = now
                if succeeded || cancelled {
                    state.rules[ruleIndex].failureCount = 0
                } else {
                    state.rules[ruleIndex].failureCount = min(state.rules[ruleIndex].failureCount + 1, 16)
                }
                state.rules[ruleIndex].lastOutcome = outcome
                state.rules[ruleIndex].nextRunAt =
                    retry
                    ? state.jobs[index].nextAttemptAt
                    : now.addingTimeInterval(state.rules[ruleIndex].minimumInterval)
            }
            try persistMutationLocked(previousState: previousState)
        }
    }

    /// Removes a persisted job whose rule no longer exists. This is a
    /// recovery path for state restored after a rule was removed in a newer build.
    public func discardOrphanedJob(jobID: UUID) throws {
        try lock.withLock {
            try ensureLoaded()
            let previousState = state
            guard let index = state.jobs.firstIndex(where: { $0.id == jobID }) else { return }
            state.jobs.remove(at: index)
            try persistMutationLocked(previousState: previousState)
        }
    }

    public func cancel(jobID: UUID, now: Date = Date()) throws {
        try lock.withLock {
            try ensureLoaded()
            let previousState = state
            guard let index = state.jobs.firstIndex(where: { $0.id == jobID }) else { return }
            let job = state.jobs[index]
            guard job.state != .running else { throw StoreError.invalidState }
            state.jobs.remove(at: index)
            if let rule = state.rules.first(where: { $0.id == job.ruleID }) {
                state.history.append(
                    AutomationRunRecord(
                        ruleID: rule.id, ruleName: rule.name, action: job.action,
                        outcome: .cancelled, startedAt: job.createdAt, finishedAt: now,
                        attempt: job.attempt, detail: "Queued automation was cancelled before execution."))
                state.history = Array(state.history.suffix(Self.maximumHistory))
            }
            try persistMutationLocked(previousState: previousState)
        }
    }

    public func nextScheduledDate(now: Date = Date()) -> Date? {
        lock.withLock {
            state.rules.filter(\.isEnabled)
                .compactMap { $0.nextRunAt ?? $0.lastRunAt?.addingTimeInterval($0.minimumInterval) }
                .filter { $0 > now }
                .min()
        }
    }

    private static func defaultRules(now: Date) -> [AutomationRule] {
        [
            AutomationRule(
                name: "Profile expiry refresh", trigger: .profileExpiry,
                action: .refreshProfiles, isEnabled: true,
                minimumInterval: 6 * 60 * 60),
            AutomationRule(
                name: "Refresh enabled sources when due", trigger: .sourceRefreshDue,
                action: .refreshDueSources, isEnabled: true,
                minimumInterval: 15 * 60),
            AutomationRule(
                name: "Full app re-sign and reinstall", trigger: .profileExpiry,
                action: .refreshApps, isEnabled: false,
                minimumInterval: 24 * 60 * 60),
        ]
    }

    private static func backoff(for attempt: Int) -> TimeInterval {
        min(6 * 60 * 60, 60 * pow(2, Double(min(max(attempt - 1, 0), 8))))
    }

    /// All public mutations require the composition root to call load first.
    /// This check runs under the store lock and must never recursively acquire it.
    private func ensureLoaded() throws {
        guard loaded, loadSucceeded else {
            throw lastError ?? StoreError.invalidState
        }
    }

    /// Restores the in-memory snapshot when an atomic disk write fails. Without
    /// this rollback, callers could observe a rule/job change that was never durable.
    private func persistMutationLocked(previousState: State) throws {
        do {
            try persistLocked()
        } catch {
            state = previousState
            throw error
        }
    }

    private func persistLocked() throws {
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(state)
            guard data.count <= Self.maximumFileBytes else { throw StoreError.oversized }
            try data.write(to: fileURL, options: .atomic)
            lastError = nil
        } catch let error as StoreError {
            lastError = error
            throw error
        } catch {
            lastError = .persistenceFailed
            throw StoreError.persistenceFailed
        }
    }
}
