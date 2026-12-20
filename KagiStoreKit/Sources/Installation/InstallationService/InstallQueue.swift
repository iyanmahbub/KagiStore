import Foundation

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
    }

    public struct Job: Identifiable, Sendable {
        public let id: UUID
        public let request: InstallRequest
        public let title: String
        public var state: JobState

        init(id: UUID = UUID(), request: InstallRequest, title: String) {
            self.id = id
            self.request = request
            self.title = title
            self.state = .waiting
        }
    }

    private let pipeline: InstallPipeline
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

    public init(pipeline: InstallPipeline) {
        self.pipeline = pipeline
    }

    /// Adds a job and starts the queue if it is idle.
    @discardableResult
    public func submit(_ request: InstallRequest, title: String) async -> UUID {
        var job = Job(request: request, title: title)
        jobs.append(job)
        let id = job.id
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
    public func cancel(_ id: UUID) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        switch jobs[index].state {
        case .waiting:
            jobs[index].state = .cancelled
            notify(jobs[index])
        case .running:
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
    public func clearFinished() {
        jobs.removeAll { job in
            switch job.state {
            case .succeeded, .failed, .cancelled:
                observers[job.id] = nil
                return true
            case .waiting, .running:
                return false
            }
        }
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

        jobs[index].state = .running(InstallProgress(stage: .validating,
                                                     fraction: 0))
        notify(jobs[index])

        // Forward progress from the pipeline into this job's state.
        let id = job.id
        await pipeline.onProgress { [weak self] progress in
            Task { await self?.applyProgress(progress, jobID: id) }
        }

        do {
            let outcome = try await pipeline.run(job.request)
            // A cancel that raced the work completing still wins: the
            // user asked to stop, so report the cancellation.
            if isRetired() {
                setState(.cancelled, for: id)
            } else {
                setState(.succeeded(outcome), for: id)
            }
        } catch is CancellationError {
            // The worker was told to stop — never shown as a failure.
            setState(.cancelled, for: id)
        } catch let failure as InstallFailure {
            if case .cancelled = failure {
                setState(.cancelled, for: id)
            } else if isRetired() {
                setState(.cancelled, for: id)
            } else {
                setState(.failed(failure.errorDescription ?? "Install failed"),
                         for: id)
            }
        } catch {
            if isRetired() {
                setState(.cancelled, for: id)
            } else {
                setState(.failed(error.localizedDescription), for: id)
            }
        }
    }

    private func applyProgress(_ progress: InstallProgress, jobID: UUID) {
        guard let index = jobs.firstIndex(where: { $0.id == jobID }) else { return }
        if case .running = jobs[index].state {
            jobs[index].state = .running(progress)
            notify(jobs[index])
        }
    }

    private func setState(_ state: JobState, for id: UUID) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        jobs[index].state = state
        notify(jobs[index])
    }

    private func notify(_ job: Job) {
        observers[job.id]?(job)
    }
}
