//
//  DownloadStore.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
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

    /// Bound persisted operation history while leaving active rows untouched.
    private static let historyLimit = 500

    private enum HistoryState: String, Codable {
        case finished
        case failed
        case cancelled
        case interrupted
        case completed
    }

    private struct HistoryRecord: Codable {
        let id: UUID
        let title: String
        let state: HistoryState
        let destination: URL?
        let isInstall: Bool
    }

    @Published private(set) var items: [Item] = []
    @Published private(set) var installQueueNotice: String?
    /// App composition may hand a completed plain download to an opted-in
    /// follow-up workflow; queue ownership remains in this store.
    var onCompletedDownload: ((URL, String) -> Void)?

    private let manager: DownloadManager
    private let log: StoreLog
    private let historyURL: URL
    private let novaDNSDynamicEnabled: @MainActor () -> Bool
    private let novaDNSDynamicClient: NovaDNSDynamicClient
    private let installRetryPolicy: RetryPolicy
    private var novaDNSDynamicTasks: [UUID: Task<Void, Never>] = [:]
    private var installQueue: InstallQueue?
    private var installRequests: [UUID: InstallRequest] = [:]
    private var installAttempts: [UUID: Int] = [:]
    private var observed: Set<UUID> = []
    private var reservedDownloadDestinations: Set<URL> = []
    private var interruptedHistoryIDs: Set<UUID> = []
    private var completedHistoryIDs: Set<UUID> = []
    /// Recent progress samples per download, for rate estimation.
    private var samples: [UUID: [(date: Date, received: Int64)]] = [:]
    #if canImport(ActivityKit) && os(iOS)
        private var liveActivities: [UUID: Activity<DownloadActivityAttributes>] = [:]
    #endif

    init(
        manager: DownloadManager, log: StoreLog = .shared,
        historyURL: URL? = nil,
        novaDNSDynamicEnabled: @escaping @MainActor () -> Bool = { false },
        novaDNSDynamicClient: NovaDNSDynamicClient = NovaDNSDynamicClient(),
        installRetryPolicy: RetryPolicy = RetryPolicy()
    ) {
        self.manager = manager
        self.log = log
        self.novaDNSDynamicEnabled = novaDNSDynamicEnabled
        self.novaDNSDynamicClient = novaDNSDynamicClient
        self.installRetryPolicy = installRetryPolicy
        self.historyURL =
            historyURL
            ?? AppEnvironment.workspaceDirectory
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

    /// Performs startup recovery before new installs are admitted and
    /// publishes any interruption or persistence warning for the UI.
    func prepareInstallQueue() async {
        guard let installQueue else { return }
        await installQueue.prepareForStartup()
        installQueueNotice = await installQueue.statusMessage()
        let recovered = await installQueue.recoveredJobs()
        var insertedRecoveredRow = false
        for record in recovered {
            guard let id = UUID(uuidString: record.id),
                !items.contains(where: { $0.id == id })
            else { continue }
            let message: String
            switch record.state {
            case .completed:
                message = "This install completed in a previous session. Verify the package and device state before retrying."
                completedHistoryIDs.insert(id)
            case .failed:
                message = "This install failed in a previous session. Review it and submit again if needed."
            case .cancelled:
                message = "This install was cancelled in a previous session."
            case .interrupted, .queued, .preparing, .running, .verifying, .retryPending:
                message = "This install was interrupted by the previous session and was not replayed. Review it and submit again."
                interruptedHistoryIDs.insert(id)
            }
            items.append(
                Item(
                    id: id, title: record.title,
                    state: .failed(message), installProgress: nil,
                    isInstall: true, speed: nil, eta: nil,
                    canRetry: false))
            insertedRecoveredRow = true
        }
        if insertedRecoveredRow { persistHistory() }
    }

    /// Starts a plain download with progress observation.
    func enqueueDownload(
        url: URL, title: String,
        expectedChecksum: String? = nil,
        expectedSize: Int64? = nil
    ) async {
        let destination = reserveDownloadDestination(named: url.lastPathComponent)
        let request = DownloadRequest(
            url: url, destination: destination,
            expectedChecksum: expectedChecksum,
            expectedSize: expectedSize)
        let id = await manager.enqueue(request)
        items.append(
            Item(
                id: id, title: title, state: .queued,
                installProgress: nil, isInstall: false,
                speed: nil, eta: nil))
        await observe(id: id, title: title)
    }

    private func reserveDownloadDestination(named name: String) -> URL {
        let directory = AppEnvironment.workspaceDirectory
            .appendingPathComponent("Downloads", isDirectory: true)
        let proposedName = URL(fileURLWithPath: name).lastPathComponent
        let safeName =
            proposedName.isEmpty || proposedName == "." || proposedName == ".."
            ? "download.bin" : proposedName
        let original = directory.appendingPathComponent(safeName)
        guard
            FileManager.default.fileExists(atPath: original.path)
                || reservedDownloadDestinations.contains(original)
        else {
            reservedDownloadDestinations.insert(original)
            return original
        }
        let ext = original.pathExtension
        let stem = original.deletingPathExtension().lastPathComponent
        var suffix = 2
        while true {
            let candidateName =
                ext.isEmpty
                ? "\(stem)-\(suffix)"
                : "\(stem)-\(suffix).\(ext)"
            let candidate = directory.appendingPathComponent(candidateName)
            if !FileManager.default.fileExists(atPath: candidate.path),
                !reservedDownloadDestinations.contains(candidate)
            {
                reservedDownloadDestinations.insert(candidate)
                return candidate
            }
            suffix += 1
        }
    }

    /// Runs a full install through the environment's pipeline.
    func startInstall(
        _ request: InstallRequest, title: String,
        retryAttempt: Int = 1,
        idempotencyKey: String? = nil
    ) async {
        guard let queue = installQueue else {
            items.append(
                Item(
                    id: UUID(), title: title,
                    state: .failed("Installation services are not ready."),
                    installProgress: nil, isInstall: true,
                    speed: nil, eta: nil))
            return
        }
        let jobID = await queue.submit(
            request, title: title,
            idempotencyKey: idempotencyKey)
        installQueueNotice = await queue.statusMessage()
        guard !items.contains(where: { $0.id == jobID }) else { return }
        installRequests[jobID] = request
        installAttempts[jobID] = max(1, retryAttempt)
        items.append(
            Item(
                id: jobID, title: title, state: .queued,
                installProgress: InstallProgress(stage: .validating, fraction: 0),
                isInstall: true, speed: nil, eta: nil))
        await observeInstall(queue: queue, id: jobID, title: title)
    }

    private func requestNovaDNSActivation() async {
        do {
            let status = try await novaDNSDynamicClient.enablePPQ()
            log.info("novadns", "PPQ activation endpoint returned HTTP \(status).")
        } catch is CancellationError {
            log.notice("novadns", "PPQ activation request was cancelled; continuing with the standard install path.")
        } catch let error as NovaDNSDynamicClient.ClientError {
            switch error {
            case .httpStatus(let status):
                log.notice("novadns", "PPQ activation endpoint returned HTTP \(status); continuing with the standard install path.")
            case .invalidResponse:
                log.notice("novadns", "PPQ activation returned an invalid response; continuing with the standard install path.")
            }
        } catch {
            log.notice("novadns", "PPQ activation request failed; continuing with the standard install path.")
        }
    }

    private func startNovaDNSRefresh(for jobID: UUID) {
        guard novaDNSDynamicTasks[jobID] == nil else { return }
        novaDNSDynamicTasks[jobID] = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.novaDNSDynamicEnabled() else { break }
                await self.requestNovaDNSActivation()
                do {
                    try await Task.sleep(nanoseconds: 10_000_000_000)
                } catch {
                    break
                }
            }
        }
    }

    private func stopNovaDNSRefresh(for jobID: UUID) {
        novaDNSDynamicTasks.removeValue(forKey: jobID)?.cancel()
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
            let installQueue
        {
            Task { await installQueue.cancel(id) }
        } else {
            Task { await manager.cancel(id) }
        }
    }

    /// Retries a failed/cancelled transfer or explicitly re-submits a failed
    /// install request. Install work is never replayed without a user action.
    func retry(id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }),
            items[index].canRetry
        else { return }
        if items[index].isInstall {
            guard let request = installRequests[id] else { return }
            let attempt = installAttempts[id] ?? 1
            guard installRetryPolicy.shouldRetry(attempt: attempt) else {
                items[index].canRetry = false
                return
            }
            guard let delay = installRetryPolicy.delay(beforeAttempt: attempt) else {
                items[index].canRetry = false
                return
            }
            let title = items[index].title
            items[index].canRetry = false
            Task { [weak self] in
                if delay > 0 {
                    do {
                        try await Task.sleep(
                            nanoseconds: UInt64(delay * 1_000_000_000))
                    } catch {
                        return
                    }
                }
                guard let self,
                    self.installRequests[id] != nil,
                    self.installAttempts[id] == attempt
                else { return }
                await self.startInstall(
                    request, title: "Retry · \(title)",
                    retryAttempt: attempt + 1)
            }
            return
        }
        Task { [weak self] in
            guard let self else { return }
            guard await manager.retry(id) else {
                if let index = items.firstIndex(where: { $0.id == id }) {
                    items[index].canRetry = false
                }
                return
            }
            observed.remove(id)
            if let title = items.first(where: { $0.id == id })?.title {
                await observe(id: id, title: title)
            }
        }
    }

    func clearFinished() {
        let removedIDs = items.compactMap { item -> UUID? in
            switch item.state {
            case .finished, .failed, .cancelled: item.id
            default: nil
            }
        }
        items.removeAll { removedIDs.contains($0.id) }
        removedIDs.forEach {
            installRequests[$0] = nil
            installAttempts[$0] = nil
            interruptedHistoryIDs.remove($0)
            completedHistoryIDs.remove($0)
        }
        persistHistory()
        let manager = self.manager
        let installQueue = self.installQueue
        Task { [weak self] in
            await manager.clearFinished()
            guard let self, let installQueue else { return }
            await installQueue.clearFinished()
            self.installQueueNotice = await installQueue.statusMessage()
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
        let wasFinished =
            items.first(where: { $0.id == id }).map { item in
                if case .finished = item.state { return true }
                return false
            } ?? false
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
            items.append(
                Item(
                    id: id, title: title, state: state,
                    installProgress: nil, isInstall: false,
                    speed: speed, eta: eta, canRetry: canRetry))
        }
        if case .finished(let url) = state {
            log.info("downloads", "Finished \(title)")
            if !wasFinished { onCompletedDownload?(url, title) }
        }
        if let item = items.first(where: { $0.id == id }) {
            updateLiveActivity(for: item)
        }
        if state.isActive {
            if interruptedHistoryIDs.insert(id).inserted { persistHistory() }
        } else {
            interruptedHistoryIDs.remove(id)
            persistHistory()
        }
    }

    /// Samples progress over the last few seconds and turns the slope
    /// into a rate; the ETA is whatever is left at that rate.
    private func estimate(
        id: UUID, received: Int64,
        total: Int64?
    ) -> (Double, TimeInterval?) {
        let now = Date()
        var window = samples[id] ?? []
        window.append((now, received))
        window.removeAll { now.timeIntervalSince($0.date) > 5 }
        samples[id] = window
        guard let first = window.first, window.count >= 2,
            now.timeIntervalSince(first.date) > 0.4
        else {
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
        let canRetry: Bool
        switch job.state {
        case .waiting:
            progress = InstallProgress(stage: .validating, fraction: 0)
            state = .queued
            canRetry = false
        case .running(let update):
            progress = update
            state = .running(received: 0, total: nil)
            canRetry = false
            if update.stage == .delivering,
                let installRequest = installRequests[id],
                installRequest.channel != .export,
                novaDNSDynamicEnabled()
            {
                startNovaDNSRefresh(for: id)
            }
        case .succeeded(let result):
            progress = InstallProgress(stage: .finished, fraction: 1)
            state = .finished(result.outputURL)
            canRetry = false
            installRequests[id] = nil
            installAttempts[id] = nil
        case .failed(let message):
            progress = nil
            state = .failed(message)
            canRetry =
                installRequests[id] != nil
                && installRetryPolicy.shouldRetry(attempt: installAttempts[id] ?? 1)
        case .cancelled:
            progress = nil
            state = .cancelled
            canRetry =
                installRequests[id] != nil
                && installRetryPolicy.shouldRetry(attempt: installAttempts[id] ?? 1)
        }
        if let index = items.firstIndex(where: { $0.id == id }) {
            items[index].state = state
            items[index].installProgress = progress
            items[index].canRetry = canRetry
        } else {
            items.append(
                Item(
                    id: id, title: title, state: state,
                    installProgress: progress, isInstall: true,
                    speed: nil, eta: nil, canRetry: canRetry))
        }
        if let item = items.first(where: { $0.id == id }) {
            updateLiveActivity(for: item)
        }
        if state.isActive {
            if interruptedHistoryIDs.insert(id).inserted { persistHistory() }
        } else {
            stopNovaDNSRefresh(for: id)
            interruptedHistoryIDs.remove(id)
            persistHistory()
        }
        refreshInstallQueueNotice()
    }

    private func refreshInstallQueueNotice() {
        guard let installQueue else { return }
        Task { [weak self] in
            let message = await installQueue.statusMessage()
            guard let self else { return }
            self.installQueueNotice = message
        }
    }

    // MARK: - Persistent terminal history

    private func restoreHistory() {
        guard let data = try? Data(contentsOf: historyURL),
            let history = try? JSONDecoder().decode([HistoryRecord].self, from: data)
        else { return }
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
            case .interrupted:
                interruptedHistoryIDs.insert(entry.id)
                restoredState = .failed(
                    "This item was interrupted by the previous app session and was not replayed. Submit it again if needed.")
            case .completed:
                completedHistoryIDs.insert(entry.id)
                restoredState = .failed(
                    "This install completed in a previous session. Verify its result before retrying.")
            }
            return Item(
                id: entry.id, title: entry.title, state: restoredState,
                installProgress: nil, isInstall: entry.isInstall,
                speed: nil, eta: nil, canRetry: false)
        }
    }

    private func persistHistory() {
        let records = items.compactMap { item -> HistoryRecord? in
            switch item.state {
            case .finished(let destination):
                return HistoryRecord(
                    id: item.id, title: item.title, state: .finished,
                    destination: destination, isInstall: item.isInstall)
            case .failed:
                // Do not persist raw server errors; they may contain source URLs.
                let state: HistoryState =
                    completedHistoryIDs.contains(item.id)
                    ? .completed
                    : (interruptedHistoryIDs.contains(item.id) ? .interrupted : .failed)
                return HistoryRecord(
                    id: item.id, title: item.title, state: state,
                    destination: nil, isInstall: item.isInstall)
            case .cancelled:
                return HistoryRecord(
                    id: item.id, title: item.title, state: .cancelled,
                    destination: nil, isInstall: item.isInstall)
            case .queued, .running, .paused, .verifying:
                return HistoryRecord(
                    id: item.id, title: item.title, state: .interrupted,
                    destination: nil, isInstall: item.isInstall)
            }
        }
        do {
            try FileManager.default.createDirectory(
                at: historyURL.deletingLastPathComponent(),
                withIntermediateDirectories: true)
            let retained = Array(records.suffix(Self.historyLimit))
            let data = try JSONEncoder().encode(retained)
            try data.write(to: historyURL, options: .atomic)
        } catch {
            log.error("downloads", "Download history could not be saved.")
        }
    }

    // MARK: - Live Activities

    private func updateLiveActivity(for item: Item) {
        #if canImport(ActivityKit) && os(iOS)
            let activityState = activityContent(for: item)
            let content = ActivityContent(
                state: activityState,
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
                detail =
                    item.installProgress?.detail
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
