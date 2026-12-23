//
//  InstallQueue.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

private typealias InstallJournalState = JobState

/// Serializes installs so only one pipeline runs at a time.
///
/// Installing is heavy work — downloads, unpacking, signing — and two
/// concurrent runs would fight over the workspace, the identity, and the
/// device link. The queue accepts everything, runs jobs one by one in
/// submission order, and surfaces per-job state to the UI.
public actor InstallQueue {
    public enum JobState: Equatable, Sendable {
        case waiting
        case running(InstallProgress)
        case succeeded(SigningResult)
        case failed(String)
        case cancelled

        var isActive: Bool {
            switch self {
            case .waiting, .running: return true
            case .succeeded, .failed, .cancelled: return false
            }
        }
    }

    public struct Job: Identifiable, Sendable {
        public let id: UUID
        public let request: InstallRequest
        public let title: String
        public let idempotencyKey: String?
        public var state: JobState
        /// Present as soon as signing/verification succeeds, even if later delivery fails.
        public var signingResult: SigningResult?
        public var signingFailure: SigningRunFailure?
        /// Attempt-scoped diagnostic; never written to the persistent journal.
        public var failureDiagnostic: InstallDiagnostic?

        init(
            id: UUID = UUID(), request: InstallRequest, title: String,
            idempotencyKey: String? = nil, state: JobState = .waiting,
            signingResult: SigningResult? = nil,
            signingFailure: SigningRunFailure? = nil,
            failureDiagnostic: InstallDiagnostic? = nil
        ) {
            self.id = id
            self.request = request
            self.title = title
            self.idempotencyKey = idempotencyKey
            self.state = state
            self.signingResult = signingResult
            self.signingFailure = signingFailure
            self.failureDiagnostic = failureDiagnostic
        }
    }

    private let pipeline: InstallPipeline
    private let jobStore: JobQueueStore?
    private let checkpointStore: JobCheckpointStore?
    private var startupPrepared = false
    private var startupReady = true
    private var persistenceError: String?
    private var recoveryNotice: String?
    private var checkpointSteps: [UUID: Int] = [:]
    private var checkpointTitles: [UUID: String] = [:]
    private var recoveredHistory: [JobRecoveryCoordinator.RecoveredJob] = []
    private var jobs: [Job] = []
    private var runningID: UUID?
    private var cancelledIDs: Set<UUID> = []
    /// Incremented when a running job is cancelled. Each worker
    /// captures the value it started under; a mismatch means the run
    /// was retired and may only land the cancellation — never a
    /// success or failure of its own.
    private var operationGeneration: UInt64 = 0
    /// The in-flight worker, so a cancel can signal it instead of
    /// letting the pipeline run to completion unobserved.
    private var runningTask: Task<Void, Never>?
    private var observers: [UUID: @Sendable (Job) -> Void] = [:]

    public init(
        pipeline: InstallPipeline,
        jobStore: JobQueueStore? = nil,
        checkpointStore: JobCheckpointStore? = nil,
        initializationError: String? = nil
    ) {
        self.pipeline = pipeline
        self.jobStore = jobStore
        self.checkpointStore = checkpointStore
        if let initializationError {
            self.startupReady = false
            self.persistenceError = initializationError
        }
    }

    /// Establishes a safe startup boundary before admitting new work.
    /// Previously active requests are marked interrupted, never replayed:
    /// the queue does not persist credential-bearing install requests and a
    /// checkpoint without an explicit safe continuation is not resumable.
    public func prepareForStartup() async {
        guard !startupPrepared else { return }
        startupPrepared = true
        guard startupReady, let jobStore else { return }
        do {
            recoveredHistory = try await JobRecoveryCoordinator().recover(
                jobStore: jobStore, checkpointStore: checkpointStore)
            let interruptedCount = recoveredHistory.filter { $0.state == .interrupted }.count
            if interruptedCount > 0 {
                recoveryNotice =
                    "\(interruptedCount) install job(s) were interrupted by the previous session and were not automatically replayed. Review and submit them again."
            }
        } catch {
            startupReady = false
            persistenceError = "Saved install jobs could not be recovered safely: \(error.localizedDescription)"
        }
    }

    /// Non-secret status surfaced by the app's install store.
    public func statusMessage() -> String? {
        persistenceError ?? recoveryNotice
    }

    /// Persisted journal summaries for the UI. No request, URL, credential,
    /// or replay token is restored from disk.
    public func recoveredJobs() -> [JobRecoveryCoordinator.RecoveredJob] {
        recoveredHistory
    }

    /// Adds a job and starts the queue if it is idle. A supplied
    /// idempotency key deduplicates active submissions from the same flow.
    @discardableResult
    public func submit(
        _ request: InstallRequest, title: String,
        idempotencyKey: String? = nil
    ) async -> UUID {
        await prepareForStartup()
        if let idempotencyKey, !idempotencyKey.isEmpty,
            let existing = jobs.first(where: {
                $0.idempotencyKey == idempotencyKey && $0.state.isActive
            })
        {
            return existing.id
        }

        let id = UUID()
        guard startupReady else {
            let message =
                persistenceError
                ?? "The install queue is unavailable because job recovery did not complete."
            let rejected = Job(
                id: id, request: request, title: title,
                idempotencyKey: idempotencyKey,
                state: .failed(message))
            jobs.append(rejected)
            notify(rejected)
            return id
        }

        do {
            if let jobStore {
                _ = try await jobStore.enqueue(id: id.uuidString)
                do {
                    let safeTitle = Self.safeJournalTitle(title)
                    try await checkpointStore?.save(
                        .init(
                            jobID: id.uuidString, state: .queued, step: 0,
                            title: safeTitle))
                } catch {
                    try? await jobStore.remove(id: id.uuidString)
                    throw error
                }
            }
        } catch {
            let message = "Install was not queued because its job state could not be saved: \(error.localizedDescription)"
            persistenceError = message
            let rejected = Job(
                id: id, request: request, title: title,
                idempotencyKey: idempotencyKey,
                state: .failed(message))
            jobs.append(rejected)
            notify(rejected)
            return id
        }

        let job = Job(
            id: id, request: request, title: title,
            idempotencyKey: idempotencyKey)
        jobs.append(job)
        checkpointSteps[id] = 0
        checkpointTitles[id] = Self.safeJournalTitle(title)
        notify(job)
        pump()
        return id
    }

    /// Observes one job's state.
    public func observe(_ id: UUID, _ handler: @escaping @Sendable (Job) -> Void) {
        observers[id] = handler
        if let job = jobs.first(where: { $0.id == id }) {
            handler(job)
        }
    }

    /// Cancels a waiting job, or signals a running one to stop.
    ///
    /// A running cancel retires the current generation and signals the
    /// worker. The row keeps its running state until that worker has
    /// unwound, so the slot is never handed to a second operation
    /// while the first is still stopping.
    public func cancel(_ id: UUID) async {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        switch jobs[index].state {
        case .waiting:
            jobs[index].state = .cancelled
            notify(jobs[index])
            do {
                try await persistTransition(for: id, to: .cancelled, step: 0)
            } catch {
                persistenceError = "Cancellation was recorded locally but could not be persisted: \(error.localizedDescription)"
            }
        case .running(let progress):
            if progress.stage == .delivering || progress.stage == .finished {
                setFailureDiagnostic(
                    InstallDiagnostic(
                        stage: progress.stage,
                        summary: "Cancellation raced the delivery result.",
                        recovery: "Verify the exported file or OTA handoff state before submitting another attempt.",
                        retryDisposition: .verifyBeforeRetry),
                    for: id)
            }
            cancelledIDs.insert(id)
            operationGeneration &+= 1
            runningTask?.cancel()
        case .succeeded, .failed, .cancelled:
            break
        }
    }

    /// Snapshot of every job, oldest first.
    public func snapshot() -> [Job] { jobs }

    /// Removes finished jobs from the list.
    public func clearFinished() async {
        let removable = jobs.filter { !$0.state.isActive }
        for job in removable {
            do {
                try await jobStore?.remove(id: job.id.uuidString)
                try await checkpointStore?.remove(jobID: job.id.uuidString)
            } catch {
                persistenceError = "Completed install history could not be fully cleared: \(error.localizedDescription)"
            }
            observers[job.id] = nil
            checkpointSteps[job.id] = nil
            checkpointTitles[job.id] = nil
        }
        let removableIDs = Set(removable.map(\.id))
        jobs.removeAll { removableIDs.contains($0.id) }
    }

    // MARK: - Queue mechanics

    private func pump() {
        guard runningID == nil else { return }
        guard let nextIndex = jobs.firstIndex(where: { $0.state == .waiting }) else { return }
        let job = jobs[nextIndex]
        runningID = job.id

        let task = Task { [weak self] in
            guard let self else { return }
            await self.execute(job)
        }
        runningTask = task
    }

    private func execute(_ job: Job) async {
        let generation = operationGeneration
        // Lifecycle cleanup runs for every path — including a retired
        // generation — exactly once, so the slot frees only after the
        // stopping worker has unwound.
        defer {
            cancelledIDs.remove(job.id)
            runningID = nil
            runningTask = nil
            pump()
        }
        guard let index = jobs.firstIndex(where: { $0.id == job.id }) else { return }
        // A cancel that landed between claiming the slot and this
        // worker starting wins; never overwrite it back to running.
        if case .cancelled = jobs[index].state { return }
        func isRetired() -> Bool {
            cancelledIDs.contains(job.id) || generation != operationGeneration
        }

        jobs[index].state = .running(
            InstallProgress(
                stage: .validating,
                fraction: 0))
        notify(jobs[index])
        do {
            try await persistTransition(for: job.id, to: .preparing, step: 0)
            try await persistTransition(for: job.id, to: .running, step: 0)
        } catch {
            persistenceError = "Install could not start because its lifecycle state could not be persisted: \(error.localizedDescription)"
            setState(
                .failed(persistenceError ?? "Install state could not be saved."),
                for: job.id)
            return
        }
        guard !isRetired(), !Task.isCancelled else {
            await finishPersisted(job.id, as: .cancelled, step: 0)
            return
        }

        // Forward progress from the pipeline into this job's state.
        let id = job.id
        await pipeline.onProgress { [weak self] progress in
            Task { await self?.applyProgress(progress, jobID: id) }
        }
        await pipeline.onSigningCompleted { [weak self] result in
            await self?.captureSigningResult(result, jobID: id)
        }

        do {
            let outcome = try await pipeline.run(job.request)
            // Retain the complete, receipt-bearing result for terminal history,
            // including if the journal write below fails ambiguously.
            captureSigningResult(outcome, jobID: id)
            // A cancel that raced the work completing still wins: the
            // user asked to stop, so report the cancellation.
            if isRetired() {
                await finishPersisted(id, as: .cancelled, step: 6)
            } else {
                do {
                    try await persistTransition(for: id, to: .verifying, step: 6)
                    try await persistTransition(for: id, to: .completed, step: 6)
                    setState(.succeeded(outcome), for: id)
                } catch {
                    persistenceError =
                        "The delivery stage completed, but its completion record could not be saved. Do not retry until you verify the output and handoff: \(error.localizedDescription)"
                    setFailureDiagnostic(
                        InstallDiagnostic(
                            stage: .finished,
                            summary: "The operation finished, but its terminal state could not be saved.",
                            recovery: "Verify the signed output and selected delivery result before submitting another attempt.",
                            retryDisposition: .verifyBeforeRetry),
                        for: id)
                    setState(
                        .failed(persistenceError ?? "Completion could not be recorded."),
                        for: id)
                }
            }
        } catch is CancellationError {
            // The worker was told to stop — never shown as a failure.
            await finishPersisted(
                id, as: .cancelled,
                step: checkpointSteps[id] ?? 0)
        } catch let failure as InstallFailure {
            if case .cancelled = failure {
                await finishPersisted(
                    id, as: .cancelled,
                    step: checkpointSteps[id] ?? 0)
            } else if isRetired() {
                await finishPersisted(
                    id, as: .cancelled,
                    step: checkpointSteps[id] ?? 0)
            } else {
                setFailureDiagnostic(
                    failure.diagnostic(at: currentStage(for: id)),
                    for: id)
                await finishPersisted(
                    id,
                    as: .failed(failure.errorDescription ?? "Install failed"),
                    step: checkpointSteps[id] ?? 0)
            }
        } catch {
            if isRetired() {
                await finishPersisted(
                    id, as: .cancelled,
                    step: checkpointSteps[id] ?? 0)
            } else {
                let stage = currentStage(for: id)
                if let signingFailure = error as? SigningRunFailure {
                    captureSigningFailure(signingFailure, jobID: id)
                    setFailureDiagnostic(
                        InstallDiagnostic(
                            stage: stage,
                            summary: "Signing could not be completed.",
                            recovery: "Review the selected signing backend, identity, profile, and package options before retrying.",
                            retryDisposition: .afterCorrection),
                        for: id)
                } else {
                    setFailureDiagnostic(
                        InstallDiagnostic(
                            stage: stage,
                            summary: "The operation failed during \(stage.displayName.lowercased()).",
                            recovery: "Review the operation status and its prerequisites. Retry only after confirming the prior attempt did not complete.",
                            retryDisposition: .manualRetry),
                        for: id)
                }
                await finishPersisted(
                    id,
                    as: .failed(error.localizedDescription),
                    step: checkpointSteps[id] ?? 0)
            }
        }
    }

    private enum PersistedTerminal {
        case failed(String)
        case cancelled
    }

    private func finishPersisted(
        _ id: UUID, as terminal: PersistedTerminal,
        step: Int
    ) async {
        do {
            switch terminal {
            case .failed(let message):
                try await persistTransition(
                    for: id, to: InstallJournalState.failed,
                    step: step)
                setState(.failed(message), for: id)
            case .cancelled:
                try await persistTransition(
                    for: id, to: InstallJournalState.cancelled,
                    step: step)
                setState(.cancelled, for: id)
            }
        } catch {
            persistenceError = "Install outcome could not be fully persisted: \(error.localizedDescription)"
            switch terminal {
            case .failed(let message): setState(.failed(message), for: id)
            case .cancelled: setState(.cancelled, for: id)
            }
        }
    }

    private func persistTransition(
        for id: UUID, to state: InstallJournalState,
        step: Int
    ) async throws {
        try await jobStore?.transition(id.uuidString, to: state)
        try await checkpointStore?.save(
            .init(
                jobID: id.uuidString,
                state: state, step: step,
                safeResumeStep: nil,
                title: checkpointTitles[id]))
    }

    private func captureSigningFailure(_ failure: SigningRunFailure, jobID: UUID) {
        guard let index = jobs.firstIndex(where: { $0.id == jobID }),
            case .running = jobs[index].state
        else { return }
        jobs[index].signingFailure = failure
        notify(jobs[index])
    }

    private func captureSigningResult(_ result: SigningResult, jobID: UUID) {
        guard let index = jobs.firstIndex(where: { $0.id == jobID }),
            case .running = jobs[index].state
        else { return }
        jobs[index].signingResult = result
        notify(jobs[index])
    }

    private func applyProgress(_ progress: InstallProgress, jobID: UUID) async {
        guard let index = jobs.firstIndex(where: { $0.id == jobID }),
            case .running = jobs[index].state
        else { return }
        jobs[index].state = .running(progress)
        notify(jobs[index])
        guard let checkpointStore else { return }
        let step: Int
        switch progress.stage {
        case .validating: step = 0
        case .downloading: step = 1
        case .inspecting: step = 2
        case .signing: step = 3
        case .packaging: step = 4
        case .delivering: step = 5
        case .finished: step = 6
        }
        guard step > (checkpointSteps[jobID] ?? -1) else { return }
        do {
            try await checkpointStore.save(
                .init(
                    jobID: jobID.uuidString,
                    state: .running, step: step,
                    safeResumeStep: nil,
                    title: checkpointTitles[jobID]))
            checkpointSteps[jobID] = step
        } catch {
            persistenceError = "Install progress could not be checkpointed; the operation is stopping safely: \(error.localizedDescription)"
            runningTask?.cancel()
        }
    }

    private func currentStage(for id: UUID) -> InstallStage {
        guard let job = jobs.first(where: { $0.id == id }),
            case .running(let progress) = job.state
        else { return .validating }
        return progress.stage
    }

    private func setFailureDiagnostic(_ diagnostic: InstallDiagnostic, for id: UUID) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        jobs[index].failureDiagnostic = diagnostic
        notify(jobs[index])
    }

    private func setState(_ state: JobState, for id: UUID) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        jobs[index].state = state
        notify(jobs[index])
    }

    private func notify(_ job: Job) {
        observers[job.id]?(job)
    }

    private static func safeJournalTitle(_ title: String) -> String {
        let scalars = title.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0)
        }
        let result = String(String.UnicodeScalarView(scalars.prefix(120)))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return result.isEmpty ? "Install" : result
    }
}
