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
        /// Where the operation is, what evidence exists, and what to do next.
        /// This is the queue's own record, not a second scheduler.
        public var operation: InstallOperation

        init(
            id: UUID = UUID(), request: InstallRequest, title: String,
            idempotencyKey: String? = nil, state: JobState = .waiting,
            signingResult: SigningResult? = nil,
            signingFailure: SigningRunFailure? = nil,
            failureDiagnostic: InstallDiagnostic? = nil,
            operation: InstallOperation? = nil
        ) {
            self.id = id
            self.request = request
            self.title = title
            self.idempotencyKey = idempotencyKey
            self.state = state
            self.signingResult = signingResult
            self.signingFailure = signingFailure
            self.failureDiagnostic = failureDiagnostic
            self.operation =
                operation
                ?? InstallOperation(
                    id: id, title: title,
                    bundleIdentifier: request.expectedBundleIdentifier,
                    deviceUDID: request.deviceUDID,
                    route: request.channel.rawValue)
        }
    }

    private let pipeline: InstallPipeline
    private let jobStore: JobQueueStore?
    /// Bounds automatic retries and decides when a retry may be offered.
    private let retryPolicy: RetryPolicy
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
    /// Package-and-device pairs currently occupying the queue.
    private var activeOperationKeys: [UUID: InstallOperationKey] = [:]
    /// Obstacles that stopped a pair and were not yet cleared by a signing step,
    /// so a retry of the same pair knows it must redo the sign-in.
    private var unresolvedObstacles: [InstallOperationKey: InstallObstacle] = [:]
    /// Pairs whose current attempt resumes a blocked sign-in.
    private var pendingAuthentication: Set<InstallOperationKey> = []

    public init(
        pipeline: InstallPipeline,
        jobStore: JobQueueStore? = nil,
        checkpointStore: JobCheckpointStore? = nil,
        initializationError: String? = nil,
        retryPolicy: RetryPolicy = RetryPolicy()
    ) {
        self.pipeline = pipeline
        self.jobStore = jobStore
        self.checkpointStore = checkpointStore
        self.retryPolicy = retryPolicy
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

    /// Reconciles a provider-confirmed installation after the app itself
    /// crashed before it could commit the queue result. The caller must have
    /// independently verified the bundle in the live device app listing.
    public func confirmRecoveredDeviceInstall(
        operationID: UUID,
        deviceUDID: String,
        bundleIdentifier: String,
        version: String
    ) async throws -> Bool {
        await prepareForStartup()
        guard !deviceUDID.isEmpty, deviceUDID.utf8.count <= 160,
            !bundleIdentifier.isEmpty, bundleIdentifier.utf8.count <= 255,
            !version.isEmpty, version.utf8.count <= 128,
            !version.unicodeScalars.contains(where: {
                CharacterSet.controlCharacters.contains($0)
            })
        else { return false }
        let jobID = operationID.uuidString
        guard let index = recoveredHistory.firstIndex(where: { $0.id == jobID }) else {
            return false
        }
        let recovered = recoveredHistory[index]
        guard let operation = recovered.operation,
            operation.route == InstallRequest.Channel.tunnel.rawValue,
            operation.deviceUDID.map({
                $0.caseInsensitiveCompare(deviceUDID) == .orderedSame
            }) ?? true,
            operation.bundleIdentifier?.caseInsensitiveCompare(bundleIdentifier) == .some(.orderedSame)
        else { return false }
        if recovered.state == .completed,
            operation.stage == InstallOperationState.deviceReported.rawValue,
            operation.deviceReportedVersion == version
        {
            return true
        }
        guard recovered.state == .interrupted,
            let jobStore,
            let checkpointStore,
            let checkpoint = try await checkpointStore.all().first(where: { $0.jobID == jobID })
        else { return false }

        let now = Date()
        let updatedOperation = JobCheckpointStore.Checkpoint.OperationSnapshot(
            bundleIdentifier: bundleIdentifier,
            deviceUDID: deviceUDID,
            route: InstallRequest.Channel.tunnel.rawValue,
            stage: InstallOperationState.deviceReported.rawValue,
            startedAt: operation.startedAt,
            updatedAt: now,
            obstacle: nil,
            recoveryAction: nil,
            recoveryAttempts: operation.recoveryAttempts,
            deviceReportedVersion: version,
            outcome: "Confirmed by InstallationProxy and a matching live device app listing.")
        let updatedCheckpoint = JobCheckpointStore.Checkpoint(
            jobID: jobID,
            state: .completed,
            step: max(checkpoint.step, 5),
            safeResumeStep: nil,
            title: checkpoint.title,
            operation: updatedOperation,
            updatedAt: now)
        try await checkpointStore.save(updatedCheckpoint)
        do {
            try await jobStore.confirmInterruptedCompletion(id: jobID)
        } catch {
            try? await checkpointStore.save(checkpoint)
            throw error
        }

        recoveredHistory[index] = JobRecoveryCoordinator.RecoveredJob(
            id: recovered.id,
            state: .completed,
            title: recovered.title,
            step: max(recovered.step, 5),
            updatedAt: now,
            operation: updatedOperation)
        if !recoveredHistory.contains(where: { $0.state == .interrupted }) {
            recoveryNotice = nil
        }
        return true
    }


    /// Adds a job and starts the queue if it is idle. A supplied
    /// idempotency key deduplicates active submissions from the same flow.
    @discardableResult
    public func submit(
        _ request: InstallRequest, title: String,
        idempotencyKey: String? = nil,
        route: String? = nil,
        attempt: Int = 1
    ) async -> UUID {
        await prepareForStartup()
        if let idempotencyKey, !idempotencyKey.isEmpty,
            let existing = jobs.first(where: {
                $0.idempotencyKey == idempotencyKey && $0.state.isActive
            })
        {
            return existing.id
        }

        // One package on one device is installed once at a time. A second
        // submission — a double tap, two screens, a retry that raced — joins the
        // operation already running instead of fighting it for the workspace,
        // the identity and the delivery channel.
        let operationKey = InstallOperationKey.key(for: request)
        if let existing = jobs.first(where: {
            $0.state.isActive && activeOperationKeys[$0.id] == operationKey
        }) {
            return existing.id
        }

        let id = UUID()
        let operation = InstallOperation(
            id: id, title: title,
            bundleIdentifier: request.expectedBundleIdentifier,
            deviceUDID: request.deviceUDID,
            route: route ?? request.channel.rawValue,
            attempts: max(1, attempt))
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
                            title: safeTitle,
                            operation: Self.snapshot(of: operation)))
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
            idempotencyKey: idempotencyKey,
            operation: operation)
        jobs.append(job)
        checkpointSteps[id] = 0
        checkpointTitles[id] = Self.safeJournalTitle(title)
        activeOperationKeys[id] = operationKey
        if let obstacle = unresolvedObstacles[operationKey], Self.blocksSigningIn(obstacle) {
            // This attempt exists because the sign-in was refused or ended; it
            // resumes there rather than pretending the session is still open.
            pendingAuthentication.insert(operationKey)
            _ = jobs[jobs.count - 1].operation.advance(
                to: .authenticating, detail: "Continuing a blocked sign-in")
        }
        notify(jobs[jobs.count - 1])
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
            jobs[index].operation.cancel()
            activeOperationKeys[id] = nil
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
            activeOperationKeys[job.id] = nil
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
            let outcome = try await pipeline.run(job.request, operationID: job.id)
            // Retain the complete, receipt-bearing result for terminal history,
            // including if the journal write below fails ambiguously.
            captureSigningResult(outcome, jobID: id)
            // A cancel that raced the work completing still wins: the
            // user asked to stop, so report the cancellation.
            if isRetired() {
                await finishPersisted(id, as: .cancelled, step: 6)
            } else {
                recordDelivery(outcome, jobID: id)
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
                recordFailure(failure, for: id)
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
                            recovery:
                                "Review the operation status and its prerequisites. Retry only after confirming the prior attempt did not complete.",
                            retryDisposition: .manualRetry),
                        for: id)
                }
                recordFailure(error, for: id)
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
                cancelOperation(for: id)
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
                title: checkpointTitles[id],
                operation: snapshot(for: id)))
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
        advanceOperation(for: jobID, to: progress)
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
                    title: checkpointTitles[jobID],
                    operation: snapshot(for: jobID)))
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

    // MARK: - Operation lifecycle

    /// Snapshots of every operation the queue knows about, for the screen.
    public func operations() -> [InstallOperation] { jobs.map(\.operation) }

    /// One operation, including its history.
    public func operation(for id: UUID) -> InstallOperation? {
        jobs.first(where: { $0.id == id })?.operation
    }

    /// Applies a device listing.
    ///
    /// This is the only entry point that can move an operation to
    /// `deviceReported`: the page must have been accepted for the expected device,
    /// must still be current, must be a complete listing, and must name the
    /// operation's own bundle identifier with a version. An unavailable,
    /// incomplete, stale or mismatched listing changes nothing, and an empty
    /// complete listing establishes absence rather than success.
    @discardableResult
    public func applyDeviceListing(
        _ listing: DeviceAppListing,
        expectation: DeviceListingExpectation = DeviceListingExpectation(),
        now: Date = Date()
    ) async -> [UUID] {
        guard case .success(let page) = listing.accepted(expectation: expectation, now: now),
            page.isComplete
        else { return [] }
        var updated: [UUID] = []
        for index in jobs.indices {
            // One gate, on the operation itself, so every caller agrees about what
            // a listing may say: the page must name this operation's bundle
            // identifier with a version, on this operation's device.
            guard let report = jobs[index].operation.deviceReport(in: page),
                jobs[index].operation.recordDeviceReport(
                    bundleIdentifier: report.bundleIdentifier, version: report.version)
            else { continue }
            updated.append(jobs[index].id)
            notify(jobs[index])
            // The queue's own state is unchanged — the pipeline already ran.
            // Only the checkpoint's operation snapshot gains the device report,
            // so a restart explains what the device said last.
            do {
                let id = jobs[index].id
                try await checkpointStore?.save(
                    .init(
                        jobID: id.uuidString,
                        state: journalState(for: id),
                        step: checkpointSteps[id] ?? 0,
                        safeResumeStep: nil,
                        title: checkpointTitles[id],
                        operation: Self.snapshot(of: jobs[index].operation)))
            } catch {
                persistenceError =
                    "The device report was applied but could not be journalled: \(error.localizedDescription)"
            }
        }
        return updated
    }

    private func advanceOperation(for id: UUID, to progress: InstallProgress) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        let next = InstallOperationState.state(for: progress.stage)
        if next == .signing, let key = activeOperationKeys[id],
            pendingAuthentication.contains(key)
        {
            // The attempt reached signing, so the sign-in it resumed is done.
            pendingAuthentication.remove(key)
            if jobs[index].operation.state == .authenticating {
                jobs[index].operation.advance(
                    to: .preparing, detail: "Sign-in completed")
            }
        }
        jobs[index].operation.advance(to: next, detail: progress.detail)
    }

    /// Keeps the evidence a finished pipeline produced and the state it allows.
    private func recordDelivery(_ result: SigningResult, jobID: UUID) {
        guard let index = jobs.firstIndex(where: { $0.id == jobID }) else { return }
        jobs[index].operation.adopt(bundleIdentifier: result.bundleIdentifier)
        let evidence: InstallEvidence
        switch result.deliveryResult {
        case .exported(let url, _):
            evidence = .prepared(url)
        case .otaHandoffOpened:
            evidence = .handedOff(.otaLink)
        case .otaFallbackExported(let url, _, _):
            evidence = .prepared(url)
        case .deviceInstalled(let deviceUDID, let sha256):
            evidence = .installationProxyCompleted(
                deviceUDID: deviceUDID, sha256: sha256)
        case .none:
            evidence = .prepared(result.outputURL)
        }
        jobs[index].operation.record(evidence: evidence)
        jobs[index].operation.advance(
            to: .awaitingDeviceEvidence,
            detail: "Waiting for a device report")
        jobs[index].operation.updateRecovery(
            InstallRecoveryPlan.plan(
                for: .awaitingDeviceEvidence,
                attempts: jobs[index].operation.attempts,
                policy: retryPolicy))
        if let key = activeOperationKeys[jobID] {
            unresolvedObstacles[key] = nil
            pendingAuthentication.remove(key)
        }
        notify(jobs[index])
    }

    /// Records a failure against the obstacle model, keeping its stage and text.
    private func recordFailure(_ error: Error, for id: UUID) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        let stage = currentStage(for: id)
        if let failure = error as? InstallFailure {
            // The attempt-scoped diagnostic the Downloads row has always shown.
            jobs[index].failureDiagnostic = failure.diagnostic(at: stage)
        }
        let runtimeObstacle = InstallObstacleMapper.map(error, at: stage)
        let plan = InstallRecoveryPlan.plan(
            for: runtimeObstacle,
            attempts: jobs[index].operation.attempts,
            policy: retryPolicy)
        jobs[index].operation.fail(runtimeObstacle, recovery: plan)
        if let key = activeOperationKeys[id], let obstacle = runtimeObstacle.obstacle {
            unresolvedObstacles[key] = obstacle
        }
        notify(jobs[index])
    }

    private func cancelOperation(for id: UUID) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        jobs[index].operation.cancel()
        notify(jobs[index])
    }

    /// The obstacles that mean "the session must be established again".
    private static func blocksSigningIn(_ obstacle: InstallObstacle) -> Bool {
        switch obstacle {
        case .authenticationRequired, .authenticationFailed, .twoFactorRejected:
            return true
        case .missingPairingRecord, .expiredPairingRecord, .transportUnavailable,
            .deviceDisconnected, .missingSigningIdentity, .missingProfile,
            .invalidSignature, .unsupportedCapability, .installationRejected,
            .verificationFailed, .cancelled, .timedOut:
            return false
        }
    }

    /// The journal state that matches what the queue already recorded.
    private func journalState(for id: UUID) -> KagiStoreKit.JobState {
        guard let job = jobs.first(where: { $0.id == id }) else { return .failed }
        switch job.state {
        case .waiting: return .queued
        case .running: return .running
        case .succeeded: return .completed
        case .failed: return .failed
        case .cancelled: return .cancelled
        }
    }

    private func snapshot(for id: UUID) -> JobCheckpointStore.Checkpoint.OperationSnapshot? {
        guard let job = jobs.first(where: { $0.id == id }) else { return nil }
        return Self.snapshot(of: job.operation)
    }

    /// The journal form of an operation: identity, stage, outcome. No secrets.
    static func snapshot(
        of operation: InstallOperation
    ) -> JobCheckpointStore.Checkpoint.OperationSnapshot {
        JobCheckpointStore.Checkpoint.OperationSnapshot(
            bundleIdentifier: operation.bundleIdentifier,
            deviceUDID: operation.deviceUDID,
            route: operation.route,
            stage: operation.state.rawValue,
            startedAt: operation.startedAt,
            updatedAt: operation.updatedAt,
            obstacle: operation.obstacle?.identifier,
            recoveryAction: operation.recovery?.action.rawValue,
            recoveryAttempts: max(0, operation.attempts - 1),
            deviceReportedVersion: operation.deviceReportedVersion,
            outcome: outcomeText(for: operation.state))
    }

    private static func outcomeText(for state: InstallOperationState) -> String? {
        switch state {
        case .deviceReported: return "installed"
        case .failed: return "failed"
        case .cancelled: return "cancelled"
        case .queued, .preparing, .authenticating, .signing, .verifyingPackage, .prepared,
            .handingOff, .handedOff, .awaitingDeviceEvidence:
            return nil
        }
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
