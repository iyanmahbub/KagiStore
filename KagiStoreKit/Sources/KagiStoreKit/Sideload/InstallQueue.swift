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
        case succeeded(SigningOutcome)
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
    public func cancel(_ id: UUID) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        switch jobs[index].state {
        case .waiting:
            jobs[index].state = .cancelled
            notify(jobs[index])
        case .running:
            cancelledIDs.insert(id)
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

        Task { [weak self] in
            await self?.execute(job)
        }
    }

    private func execute(_ job: Job) async {
        guard let index = jobs.firstIndex(where: { $0.id == job.id }) else {
            runningID = nil
            return
        }
        if cancelledIDs.contains(job.id) {
            cancelledIDs.remove(job.id)
            jobs[index].state = .cancelled
            notify(jobs[index])
            runningID = nil
            pump()
            return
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
            setState(.succeeded(outcome), for: id)
        } catch let failure as InstallFailure {
            if case .cancelled = failure {
                setState(.cancelled, for: id)
            } else {
                setState(.failed(failure.errorDescription ?? "Install failed"),
                         for: id)
            }
        } catch {
            setState(.failed(error.localizedDescription), for: id)
        }

        runningID = nil
        pump()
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
