import Foundation
import SwiftUI
import KagiStoreKit

/// Bridges the download queue and the install pipeline into one observable
/// list for the Downloads screen.
@MainActor
final class DownloadStore: ObservableObject {
    /// One visible row.
    struct Item: Identifiable, Equatable {
        let id: UUID
        let title: String
        let state: DownloadState
        /// Present for install jobs rather than plain downloads.
        let installProgress: InstallProgress?
        let isInstall: Bool
    }

    @Published private(set) var items: [Item] = []

    private let manager: DownloadManager
    private let log: StoreLog
    private var observed: Set<UUID> = []

    init(manager: DownloadManager, log: StoreLog = .shared) {
        self.manager = manager
        self.log = log
    }

    /// Rows currently transferring or waiting.
    var activeCount: Int {
        items.filter { $0.state.isActive || $0.installProgress != nil }.count
    }

    var hasFailures: Bool {
        items.contains {
            if case .failed = $0.state { return true }
            return false
        }
    }

    /// Starts a plain download with progress observation.
    func enqueueDownload(url: URL, title: String,
                         expectedChecksum: String? = nil,
                         expectedSize: Int64? = nil) async {
        let destination = AppEnvironment.workspaceDirectory
            .appendingPathComponent("Downloads", isDirectory: true)
            .appendingPathComponent(url.lastPathComponent)
        let request = DownloadRequest(url: url, destination: destination,
                                      expectedChecksum: expectedChecksum,
                                      expectedSize: expectedSize)
        let id = await manager.enqueue(request)
        items.append(Item(id: id, title: title, state: .queued,
                          installProgress: nil, isInstall: false))
        await observe(id: id, title: title)
    }

    /// Runs a full install through the environment's pipeline.
    func startInstall(_ request: InstallRequest, title: String) async {
        let pipeline = AppEnvironment.activePipeline ?? InstallPipeline(
            material: { _ in throw InstallFailure.identityUnavailable("signing not configured") })
        let queue = InstallQueue(pipeline: pipeline)
        let jobID = await queue.submit(request, title: title)
        items.append(Item(id: jobID, title: title, state: .queued,
                          installProgress: InstallProgress(stage: .validating, fraction: 0),
                          isInstall: true))
        await observeInstall(queue: queue, id: jobID, title: title)
    }

    func pause(id: UUID) {
        Task { await manager.pause(id) }
    }

    func resume(id: UUID) {
        Task { await manager.resume(id) }
    }

    func cancel(id: UUID) {
        Task { await manager.cancel(id) }
        if let index = items.firstIndex(where: { $0.id == id }) {
            items[index].state = .cancelled
        }
    }

    func clearFinished() {
        items.removeAll { item in
            switch item.state {
            case .finished, .failed, .cancelled:
                return item.installProgress == nil
            default:
                return false
            }
        }
        Task { await manager.clearFinished() }
    }

    // MARK: - Observation

    private func observe(id: UUID, title: String) async {
        guard !observed.contains(id) else { return }
        observed.insert(id)
        await manager.observe(id) { [weak self] _, state in
            Task { @MainActor in
                self?.applyDownloadState(state, id: id, title: title)
            }
        }
    }

    private func applyDownloadState(_ state: DownloadState, id: UUID, title: String) {
        if let index = items.firstIndex(where: { $0.id == id }) {
            items[index].state = state
        } else {
            items.append(Item(id: id, title: title, state: state,
                              installProgress: nil, isInstall: false))
        }
        if case .finished = state {
            log.info("downloads", "Finished \(title)")
        }
    }

    private func observeInstall(queue: InstallQueue, id: UUID, title: String) async {
        await queue.observe(id) { [weak self] job in
            Task { @MainActor in
                self?.applyInstallState(job, id: id, title: title)
            }
        }
    }

    private func applyInstallState(_ job: InstallQueue.Job, id: UUID, title: String) {
        let progress: InstallProgress?
        let state: DownloadState
        switch job.state {
        case .waiting:
            progress = InstallProgress(stage: .validating, fraction: 0)
            state = .queued
        case .running(let update):
            progress = update
            state = .running(received: 0, total: nil)
        case .succeeded:
            progress = InstallProgress(stage: .finished, fraction: 1)
            state = .finished(AppEnvironment.workspaceDirectory
                .appendingPathComponent("Exports"))
        case .failed(let message):
            progress = nil
            state = .failed(message)
        case .cancelled:
            progress = nil
            state = .cancelled
        }
        if let index = items.firstIndex(where: { $0.id == id }) {
            items[index].state = state
            items[index].installProgress = progress
        } else {
            items.append(Item(id: id, title: title, state: state,
                              installProgress: progress, isInstall: true))
        }
    }
}
