// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreDomain

/// Serial multi-IPA signing queue.
///
/// Signing is deliberately serialized: zsign writes beside the staged bundle, so two
/// concurrent runs on the same archive would corrupt `_CodeSignature`. The actor keeps
/// one job in flight, exposes progress for the Batch Signer console, and supports
/// cancellation plus retry of only the failed jobs.
public actor BatchSigningCoordinator {
    /// One `.ipa` to sign with a shared configuration.
    public struct Job: Identifiable, Sendable, Equatable {
        public let id: UUID
        public let name: String
        public let archiveURL: URL
        public var status: Status
        public var artifact: SignedArchiveArtifact?
        public var errorMessage: String?

        public init(id: UUID = UUID(),
                                    name: String,
                                    archiveURL: URL,
                                    status: Status = .queued,
                                    artifact: SignedArchiveArtifact? = nil,
                                    errorMessage: String? = nil) {
            self.id = id
            self.name = name
            self.archiveURL = archiveURL
            self.status = status
            self.artifact = artifact
            self.errorMessage = errorMessage
        }
    }

    public enum Status: String, Sendable, Equatable {
        case queued
        case signing
        case succeeded
        case failed
        case cancelled
    }

    /// Result of one full queue drain.
    public struct RunSummary: Sendable, Equatable {
        public var succeeded: [Job]
        public var failed: [Job]
        public var cancelledCount: Int

        public var totalCount: Int { succeeded.count + failed.count + cancelledCount }
        public var description: String {
            "Signed \(succeeded.count) of \(totalCount) archive(s); \(failed.count) failed."
        }

        public init(succeeded: [Job] = [], failed: [Job] = [], cancelledCount: Int = 0) {
            self.succeeded = succeeded
            self.failed = failed
            self.cancelledCount = cancelledCount
        }
    }

    /// Signs one archive with a fully resolved certificate or Apple ID session.
    public typealias SignOperation = @Sendable (URL, SigningConfiguration) async throws -> SignedArchiveArtifact
    /// Receives per-job status changes for the UI.
    public typealias ProgressHandler = @Sendable (Job) -> Void

    private var jobs: [Job] = []
    private var isCancelled = false
    private var currentTask: Task<Void, Never>?
    private var progressHandler: ProgressHandler?

    public init() {}

    public var queuedCount: Int { jobs.filter { $0.status == .queued }.count }
    public var allJobs: [Job] { jobs }
    public var isRunning: Bool { currentTask != nil }

    /// Replaces the queue with `archives` sharing one configuration.
    public func load(archives: [URL], configuration: SigningConfiguration) {
        jobs = archives.map { url in
            Job(name: url.deletingPathExtension().lastPathComponent, archiveURL: url)
        }
        _ = configuration
    }

    public func enqueue(archiveURL: URL, name: String? = nil) -> UUID {
        let job = Job(name: name ?? archiveURL.deletingPathExtension().lastPathComponent, archiveURL: archiveURL)
        jobs.append(job)
        return job.id
    }

    public func setProgressHandler(_ handler: ProgressHandler?) {
        progressHandler = handler
    }

    /// Signs every queued job serially. Cancelling the returned task stops after the current job.
    @discardableResult
    public func run(configuration: SigningConfiguration, operation: @escaping SignOperation) async -> RunSummary {
        guard currentTask == nil else {
            return RunSummary(failed: jobs.filter { $0.status == .queued })
        }
        isCancelled = false
        var summary = RunSummary()
        let task = Task {}
        currentTask = task
        defer { currentTask = nil }

        for index in jobs.indices where jobs[index].status == .queued {
            if isCancelled || Task.isCancelled {
                for remainder in jobs.indices where jobs[remainder].status == .queued {
                    jobs[remainder].status = .cancelled
                    summary.cancelledCount += 1
                }
                notify(index: index)
                break
            }
            jobs[index].status = .signing
            notify(index: index)
            do {
                let artifact = try await operation(jobs[index].archiveURL, configuration)
                jobs[index].artifact = artifact
                jobs[index].status = .succeeded
                summary.succeeded.append(jobs[index])
            } catch is CancellationError {
                jobs[index].status = .cancelled
                summary.cancelledCount += 1
            } catch {
                jobs[index].status = .failed
                jobs[index].errorMessage = error.localizedDescription
                summary.failed.append(jobs[index])
            }
            notify(index: index)
        }
        return summary
    }

    /// Re-queues failed jobs so a retry touches only what broke.
    public func retryFailed() -> [UUID] {
        var ids: [UUID] = []
        for index in jobs.indices where jobs[index].status == .failed {
            jobs[index].status = .queued
            jobs[index].errorMessage = nil
            ids.append(jobs[index].id)
            notify(index: index)
        }
        return ids
    }

    public func cancel() {
        isCancelled = true
        currentTask?.cancel()
    }

    public func reset() {
        jobs.removeAll()
        isCancelled = false
        currentTask = nil
    }

    /// Removes succeeded artifacts on request (e.g. user discarded the batch results).
    public func discardArtifacts(fileManager: FileManager = .default) {
        for job in jobs where job.status == .succeeded {
            if let artifact = job.artifact {
                try? fileManager.removeItem(at: artifact.signedIPAURL)
            }
        }
        jobs.removeAll { $0.status == .succeeded }
    }

    private func notify(index: Int) {
        progressHandler?(jobs[index])
    }
}
