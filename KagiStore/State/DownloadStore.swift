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
        var state: DownloadState
        /// Present for install jobs rather than plain downloads.
        var installProgress: InstallProgress?
        let isInstall: Bool
        /// Transfer rate over the recent sampling window, bytes per second.
        var speed: Double?
        /// Estimated seconds left at the current rate, when known.
        var eta: TimeInterval?
    }

    @Published private(set) var items: [Item] = []

    private let manager: DownloadManager
    private let log: StoreLog
    private var observed: Set<UUID> = []
    /// Recent progress samples per download, for rate estimation.
    private var samples: [UUID: [(date: Date, received: Int64)]] = [:]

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
                          installProgress: nil, isInstall: false,
                          speed: nil, eta: nil))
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
                          isInstall: true, speed: nil, eta: nil))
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
        var speed: Double?
        var eta: TimeInterval?
        if case .running(let received, let total) = state {
            (speed, eta) = estimate(id: id, received: received, total: total)
        } else {
            samples[id] = nil
        }
        if let index = items.firstIndex(where: { $0.id == id }) {
            items[index].state = state
            items[index].speed = speed
            items[index].eta = eta
        } else {
            items.append(Item(id: id, title: title, state: state,
                              installProgress: nil, isInstall: false,
                              speed: speed, eta: eta))
        }
        if case .finished = state {
            log.info("downloads", "Finished \(title)")
        }
    }

    /// Samples progress over the last few seconds and turns the slope
    /// into a rate; the ETA is whatever is left at that rate.
    private func estimate(id: UUID, received: Int64,
                          total: Int64?) -> (Double, TimeInterval?) {
        let now = Date()
        var window = samples[id] ?? []
        window.append((now, received))
        window.removeAll { now.timeIntervalSince($0.date) > 5 }
        samples[id] = window
        guard let first = window.first, window.count >= 2,
              now.timeIntervalSince(first.date) > 0.4 else {
            return (0, nil)
        }
        let delta = Double(received - first.received)
        let rate = delta / now.timeIntervalSince(first.date)
        guard rate > 0 else { return (0, nil) }
        guard let total, received < total else { return (rate, nil) }
        return (rate, TimeInterval(Double(total - received) / rate))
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
                              installProgress: progress, isInstall: true,
                              speed: nil, eta: nil))
        }
    }
}
