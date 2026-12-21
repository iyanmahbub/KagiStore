import Foundation
import SwiftUI
import KagiStoreKit
#if canImport(ActivityKit) && os(iOS)
@preconcurrency import ActivityKit
#endif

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
        /// Retry is available only while the original in-memory request exists.
        var canRetry = false
    }

    private enum HistoryState: String, Codable {
        case finished
        case failed
        case cancelled
    }

    private struct HistoryRecord: Codable {
        let id: UUID
        let title: String
        let state: HistoryState
        let destination: URL?
        let isInstall: Bool
    }

    @Published private(set) var items: [Item] = []

    private let manager: DownloadManager
    private let log: StoreLog
    private let historyURL: URL
    private var installQueue: InstallQueue?
    private var observed: Set<UUID> = []
    /// Recent progress samples per download, for rate estimation.
    private var samples: [UUID: [(date: Date, received: Int64)]] = [:]
    #if canImport(ActivityKit) && os(iOS)
    private var liveActivities: [UUID: Activity<DownloadActivityAttributes>] = [:]
    #endif

    init(manager: DownloadManager, log: StoreLog = .shared,
         historyURL: URL? = nil) {
        self.manager = manager
        self.log = log
        self.historyURL = historyURL ?? AppEnvironment.workspaceDirectory
            .appendingPathComponent("download-history.json")
        restoreHistory()
        #if canImport(ActivityKit) && os(iOS)
        liveActivities = [:]
        let previousActivities = Activity<DownloadActivityAttributes>.activities
        Task {
            for activity in previousActivities {
                let old = activity.content.state
                let interrupted = DownloadActivityAttributes.ContentState(
                    title: old.title,
                    detail: "Interrupted",
                    progress: old.progress,
                    receivedBytes: old.receivedBytes,
                    totalBytes: old.totalBytes,
                    speedBytesPerSecond: nil,
                    isInstall: old.isInstall)
                await activity.end(
                    ActivityContent(state: interrupted, staleDate: nil),
                    dismissalPolicy: .immediate)
            }
        }
        #endif
    }

    /// Rows currently transferring or waiting.
    var activeCount: Int {
        items.filter { $0.state.isActive }.count
    }

    var hasFailures: Bool {
        items.contains {
            if case .failed = $0.state { return true }
            return false
        }
    }

    func configureInstallQueue(_ queue: InstallQueue) {
        installQueue = queue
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
        guard let queue = installQueue else {
            items.append(Item(id: UUID(), title: title,
                              state: .failed("Installation services are not ready."),
                              installProgress: nil, isInstall: true,
                              speed: nil, eta: nil))
            return
        }
        let jobID = await queue.submit(request, title: title)
        items.append(Item(id: jobID, title: title, state: .queued,
                          installProgress: InstallProgress(stage: .validating, fraction: 0),
                          isInstall: true, speed: nil, eta: nil))
        await observeInstall(queue: queue, id: jobID, title: title)
    }

    func pause(id: UUID) {
        guard items.first(where: { $0.id == id })?.isInstall != true else { return }
        Task { await manager.pause(id) }
    }

    func resume(id: UUID) {
        guard items.first(where: { $0.id == id })?.isInstall != true else { return }
        Task { await manager.resume(id) }
    }

    func cancel(id: UUID) {
        if items.first(where: { $0.id == id })?.isInstall == true,
           let installQueue {
            Task { await installQueue.cancel(id) }
        } else {
            Task { await manager.cancel(id) }
        }
    }

    /// Retries a failed/cancelled plain download from byte zero. Install jobs
    /// remain owned by InstallQueue and are never replayed implicitly.
    func retry(id: UUID) {
        guard let item = items.first(where: { $0.id == id }), !item.isInstall,
              item.canRetry else { return }
        Task { [weak self] in
            guard let self, await manager.retry(id) else { return }
            observed.remove(id)
            if let title = items.first(where: { $0.id == id })?.title {
                await observe(id: id, title: title)
            }
        }
    }

    func clearFinished() {
        items.removeAll { item in
            switch item.state {
            case .finished, .failed, .cancelled:
                return true
            default:
                return false
            }
        }
        persistHistory()
        Task {
            await manager.clearFinished()
            await installQueue?.clearFinished()
        }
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
        let canRetry: Bool
        switch state {
        case .failed, .cancelled: canRetry = true
        default: canRetry = false
        }
        if let index = items.firstIndex(where: { $0.id == id }) {
            items[index].state = state
            items[index].speed = speed
            items[index].eta = eta
            items[index].canRetry = canRetry
        } else {
            items.append(Item(id: id, title: title, state: state,
                              installProgress: nil, isInstall: false,
                              speed: speed, eta: eta, canRetry: canRetry))
        }
        if case .finished = state {
            log.info("downloads", "Finished \(title)")
        }
        if let item = items.first(where: { $0.id == id }) {
            updateLiveActivity(for: item)
        }
        if !state.isActive { persistHistory() }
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
        case .succeeded(let result):
            progress = InstallProgress(stage: .finished, fraction: 1)
            state = .finished(result.outputURL)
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
        if let item = items.first(where: { $0.id == id }) {
            updateLiveActivity(for: item)
        }
        if !state.isActive { persistHistory() }
    }

    // MARK: - Persistent terminal history

    private func restoreHistory() {
        guard let data = try? Data(contentsOf: historyURL),
              let history = try? JSONDecoder().decode([HistoryRecord].self, from: data) else { return }
        items = history.compactMap { entry in
            let restoredState: DownloadState
            switch entry.state {
            case .finished:
                guard let destination = entry.destination else { return nil }
                restoredState = .finished(destination)
            case .failed:
                restoredState = .failed("This item failed before the previous app session ended.")
            case .cancelled:
                restoredState = .cancelled
            }
            return Item(id: entry.id, title: entry.title, state: restoredState,
                        installProgress: nil, isInstall: entry.isInstall,
                        speed: nil, eta: nil, canRetry: false)
        }
    }

    private func persistHistory() {
        let records = items.compactMap { item -> HistoryRecord? in
            switch item.state {
            case .finished(let destination):
                return HistoryRecord(id: item.id, title: item.title, state: .finished,
                                     destination: destination, isInstall: item.isInstall)
            case .failed:
                // Do not persist raw server errors; they may contain source URLs.
                return HistoryRecord(id: item.id, title: item.title, state: .failed,
                                     destination: nil, isInstall: item.isInstall)
            case .cancelled:
                return HistoryRecord(id: item.id, title: item.title, state: .cancelled,
                                     destination: nil, isInstall: item.isInstall)
            case .queued, .running, .paused, .verifying:
                return nil
            }
        }
        do {
            try FileManager.default.createDirectory(
                at: historyURL.deletingLastPathComponent(),
                withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(records)
            try data.write(to: historyURL, options: .atomic)
        } catch {
            log.error("downloads", "Download history could not be saved.")
        }
    }

    // MARK: - Live Activities

    private func updateLiveActivity(for item: Item) {
        #if canImport(ActivityKit) && os(iOS)
        let activityState = activityContent(for: item)
        let content = ActivityContent(state: activityState,
                                     staleDate: Date().addingTimeInterval(60))
        let isActive: Bool
        switch item.state {
        case .queued: isActive = liveActivities[item.id] != nil
        case .running, .paused, .verifying: isActive = true
        case .finished, .failed, .cancelled: isActive = false
        }
        let activitiesEnabled = ActivityAuthorizationInfo().areActivitiesEnabled
        Task { [weak self] in
            guard let self else { return }
            if let activity = liveActivities[item.id] {
                if isActive {
                    if activitiesEnabled { await activity.update(content) }
                } else {
                    await activity.end(content, dismissalPolicy: .after(Date().addingTimeInterval(300)))
                    liveActivities[item.id] = nil
                }
            } else if isActive && activitiesEnabled {
                do {
                    let activity = try Activity.request(
                        attributes: DownloadActivityAttributes(id: item.id),
                        content: content,
                        pushType: nil)
                    liveActivities[item.id] = activity
                } catch {
                    log.notice("downloads", "Live Activity could not be started.")
                }
            }
        }
        #endif
    }

    #if canImport(ActivityKit) && os(iOS)
    private func activityContent(for item: Item) -> DownloadActivityAttributes.ContentState {
        let detail: String
        let progress: Double?
        var received: Int64?
        var total: Int64?
        switch item.state {
        case .queued:
            detail = "Queued"
            progress = item.installProgress?.fraction
        case .running(let bytes, let expected):
            detail = item.installProgress?.detail
                ?? item.installProgress?.stage.displayName
                ?? (item.isInstall ? "Installing" : "Downloading")
            progress = item.installProgress?.fraction ?? item.state.fraction
            received = item.installProgress?.bytesReceived ?? bytes
            total = item.installProgress?.bytesExpected ?? expected
        case .paused(let bytes, let expected):
            detail = "Paused"
            progress = item.state.fraction
            received = bytes
            total = expected
        case .verifying:
            detail = "Verifying"
            progress = 1
        case .finished:
            detail = "Complete"
            progress = 1
        case .failed:
            detail = "Failed"
            progress = nil
        case .cancelled:
            detail = "Cancelled"
            progress = nil
        }
        return DownloadActivityAttributes.ContentState(
            title: item.title,
            detail: detail,
            progress: progress,
            receivedBytes: received,
            totalBytes: total,
            speedBytesPerSecond: item.speed,
            isInstall: item.isInstall)
    }

    #endif
}
