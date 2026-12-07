// Copyright (c) KagiStore. All rights reserved.

import ActivityKit
import Foundation
import Observation

/// Lifecycle states exposed by the download queue.
public enum ManagedDownloadStatus: String, Codable, Sendable {
    case queued, downloading, paused, completed, failed
}

/// Metadata for one locally managed package transfer, including live progress and ETA.
public struct ManagedDownload: Codable, Identifiable, Hashable, Sendable {
    public let id: UUID
    public let name: String
    public let remoteURL: URL
    public let fileName: String
    public var status: ManagedDownloadStatus
    public var errorMessage: String?
    public var localURL: URL?
    /// Bytes received so far; zero until the transfer reports progress.
    public var bytesReceived: Int64
    /// Total bytes advertised by the server, when known.
    public var totalBytes: Int64?
    /// Smoothed throughput in bytes per second.
    public var bytesPerSecond: Double
    /// Remaining seconds derived from the smoothed throughput.
    public var estimatedSecondsRemaining: Double?
    public var updatedAt: Date

    public init(id: UUID = UUID(), name: String, remoteURL: URL, fileName: String? = nil, status: ManagedDownloadStatus = .queued) {
        self.id = id
        self.name = name
        self.remoteURL = remoteURL
        self.fileName = fileName ?? remoteURL.lastPathComponent
        self.status = status
        self.bytesReceived = 0
        self.totalBytes = nil
        self.bytesPerSecond = 0
        self.estimatedSecondsRemaining = nil
        self.updatedAt = .now
    }

    /// Fractional progress in `0...1`, or nil while the total size is unknown.
    public var progress: Double? {
        guard let totalBytes, totalBytes > 0 else { return nil }
        return min(1, max(0, Double(bytesReceived) / Double(totalBytes)))
    }

    /// Human-readable speed such as `12.4 MB/s`.
    public var speedDescription: String {
        guard bytesPerSecond > 0 else { return "—" }
        return "\(ByteCountFormatter.string(fromByteCount: Int64(bytesPerSecond), countStyle: .file))/s"
    }

    /// Human-readable ETA such as `2m 10s`.
    public var etaDescription: String {
        guard let estimatedSecondsRemaining, estimatedSecondsRemaining.isFinite, estimatedSecondsRemaining >= 0 else {
            return "—"
        }
        let total = Int(estimatedSecondsRemaining.rounded())
        let minutes = total / 60
        let seconds = total % 60
        return minutes > 0 ? "\(minutes)m \(seconds)s" : "\(seconds)s"
    }

    /// Compact percentage for the floating overlay, or "—" when the server sent no length.
    public var progressPercentText: String {
        guard let progress else { return "—" }
        return "\(Int((progress * 100).rounded()))%"
    }

    /// One-line status used by the overlay bar.
    public var statusLine: String {
        switch status {
        case .queued: "Waiting"
        case .downloading: "\(speedDescription) · \(etaDescription) left"
        case .paused: "Paused"
        case .completed: "Complete"
        case .failed: errorMessage ?? "Failed"
        }
    }
}

/// Backwards-compatible name for the download lifecycle enum.
public typealias DownloadStatus = ManagedDownloadStatus

/// Schedules package and tweak downloads, persists queue state, mirrors active work to
/// Live Activities, and reports speed/ETA for the Downloads console.
@MainActor @Observable
public final class DownloadManager {
    public private(set) var downloads: [ManagedDownload] = []
    private let fileManager: FileManager
    private let defaults: UserDefaults
    private let maximumConcurrentDownloads: Int
    private let destinationDirectory: URL?
    @ObservationIgnored private var tasks: [UUID: Task<Void, Never>] = [:]
    /// Transfers occupying a concurrency slot. Background transfers are counted here even
    /// though no `Task` outlives `start`, because their slot is released by the terminal event.
    @ObservationIgnored private var inFlight: Set<UUID> = []
    private let persistenceKey = "managed-downloads-v1"
    /// Background transport so transfers survive app suspension; `nil` falls back to in-process streaming.
    @ObservationIgnored private let backgroundTransport: BackgroundDownloadTransport?

    public init(
        fileManager: FileManager = .default,
        defaults: UserDefaults = .standard,
        maximumConcurrentDownloads: Int = 3,
        destinationDirectory: URL? = nil,
        usesBackgroundSession: Bool = true
    ) {
        self.fileManager = fileManager
        self.defaults = defaults
        self.maximumConcurrentDownloads = max(1, maximumConcurrentDownloads)
        self.destinationDirectory = destinationDirectory
        let stagingRoot = destinationDirectory
            ?? fileManager.temporaryDirectory.appendingPathComponent("KagiDownloads", isDirectory: true)
        self.backgroundTransport = usesBackgroundSession
            ? BackgroundDownloadTransport(stagingDirectory: stagingRoot, fileManager: fileManager)
            : nil
        if let data = defaults.data(forKey: persistenceKey),
           let restored = try? JSONDecoder().decode([ManagedDownload].self, from: data) {
            downloads = restored.map { item in
                var item = item
                if item.status == .downloading { item.status = .queued }
                return item
            }
        }
        // Handler first: `resumeInterruptedDownloads` starts transfers that may emit
        // progress or completion before `init` returns.
        installTransportHandler()
        resumeInterruptedDownloads()
    }

    /// Wires the transport's events to this queue exactly once, so concurrent transfers
    /// cannot clobber each other's handler registration.
    private func installTransportHandler() {
        guard let backgroundTransport else { return }
        backgroundTransport.setEventHandler { [weak self] event in
            Task { @MainActor in
                self?.applyTransportEvent(event)
            }
        }
    }

    public var activeCount: Int { downloads.filter { $0.status == .queued || $0.status == .downloading }.count }

    /// Aggregate progress across all in-flight transfers for the overlay bar.
    public var aggregateProgress: Double {
        let active = downloads.filter { $0.status == .downloading }
        let totals = active.compactMap { download -> (Int64, Int64)? in
            guard let total = download.totalBytes, total > 0 else { return nil }
            return (download.bytesReceived, total)
        }
        let received = totals.reduce(Int64(0)) { $0 + $1.0 }
        let expected = totals.reduce(Int64(0)) { $0 + $1.1 }
        guard expected > 0 else { return 0 }
        return min(1, Double(received) / Double(expected))
    }

    @discardableResult
    public func enqueue(name: String, from url: URL, fileName: String? = nil) -> UUID {
        var entry = ManagedDownload(name: name, remoteURL: url, fileName: fileName)
        if URL(fileURLWithPath: entry.fileName).pathExtension.isEmpty {
            entry = ManagedDownload(id: entry.id, name: entry.name, remoteURL: entry.remoteURL, fileName: "\(entry.fileName).ipa")
        }
        downloads.append(entry)
        persist()
        scheduleQueuedDownloads()
        return entry.id
    }

    public func pause(_ id: UUID) {
        guard let index = index(for: id), downloads[index].status == .downloading || downloads[index].status == .queued else { return }
        downloads[index].status = .paused
        downloads[index].updatedAt = .now
        // Background transfers have no live placeholder task here; `pause` handles both paths.
        tasks[id]?.cancel()
        tasks[id] = nil
        inFlight.remove(id)
        // `pause` keeps a resume token; `cancel` would throw the partial download away.
        if let backgroundTransport {
            backgroundTransport.pause(id: id)
        }
        persist()
        updateActivity(for: downloads[index], status: "Paused", progress: downloads[index].progress ?? 0)
        scheduleQueuedDownloads()
    }

    public func resume(_ id: UUID) {
        guard let index = index(for: id), downloads[index].status == .paused else { return }
        downloads[index].status = .queued
        // Keep `bytesReceived`: the transport replays its resume token from that offset, so
        // resetting here would report a fresh 0% while the server continues at 80%.
        downloads[index].bytesPerSecond = 0
        downloads[index].estimatedSecondsRemaining = nil
        downloads[index].updatedAt = .now
        persist()
        scheduleQueuedDownloads()
    }

    public func cancel(_ id: UUID) {
        tasks[id]?.cancel()
        tasks[id] = nil
        inFlight.remove(id)
        if let backgroundTransport {
            backgroundTransport.cancel(id: id)
        }
        downloads.removeAll { $0.id == id }
        persist()
        endActivity(id)
        scheduleQueuedDownloads()
    }

    /// Re-queues entries that were mid-transfer when the app was terminated.
    public func resumeInterruptedDownloads() {
        scheduleQueuedDownloads()
    }

    private func scheduleQueuedDownloads() {
        while inFlight.count < maximumConcurrentDownloads,
              let entry = downloads.first(where: { $0.status == .queued && !inFlight.contains($0.id) }) {
            guard let index = index(for: entry.id) else { continue }
            downloads[index].status = .downloading
            downloads[index].updatedAt = .now
            let taskID = entry.id
            inFlight.insert(taskID)
            tasks[taskID] = Task { [weak self] in
                guard let self else { return }
                await self.performDownload(taskID)
            }
            updateActivity(for: downloads[index], status: "Downloading", progress: 0.05)
        }
        persist()
    }

    /// Foreground streaming session; used when background transfers are unavailable.
    private static let foregroundSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = true
        config.timeoutIntervalForRequest = 3_600
        config.timeoutIntervalForResource = 86_400
        return URLSession(configuration: config)
    }()

    private func performDownload(_ id: UUID) async {
        if let backgroundTransport {
            performBackgroundDownload(id, transport: backgroundTransport)
            // The slot stays held in `inFlight` until the transport reports finished/failed;
            // this placeholder task is done, so drop it to avoid retaining a completed Task.
            tasks[id] = nil
            return
        }
        await performStreamingDownload(id)
    }

    /// Hands the transfer to the background session; progress and completion arrive through
    /// ``applyTransportEvent(_:)``, which also clears the placeholder task slot.
    private func performBackgroundDownload(_ id: UUID, transport: BackgroundDownloadTransport) {
        guard let index = index(for: id) else { return }
        let entry = downloads[index]
        let imports: URL
        do {
            imports = try importsDirectory()
        } catch {
            fail(id, message: error.localizedDescription)
            return
        }
        let destination = uniqueDestination(in: imports, name: entry.fileName)
        transport.start(id: id, url: entry.remoteURL, destination: destination)
    }

    /// Applies one background-session callback to the queue model.
    fileprivate func applyTransportEvent(_ event: BackgroundDownloadTransport.Event) {
        switch event {
        case .progress(let id, let received, let expected):
            guard let index = index(for: id) else { return }
            if let expected { downloads[index].totalBytes = expected }
            downloads[index].bytesReceived = received
            downloads[index].updatedAt = .now
            updateActivity(for: downloads[index], status: "Downloading", progress: downloads[index].progress ?? 0.05)
        case .finished(let id, let fileURL):
            inFlight.remove(id)
            guard let index = index(for: id) else {
                tasks[id] = nil
                persist()
                scheduleQueuedDownloads()
                return
            }
            downloads[index].localURL = fileURL
            downloads[index].status = .completed
            downloads[index].errorMessage = nil
            downloads[index].bytesReceived = downloads[index].totalBytes ?? downloads[index].bytesReceived
            downloads[index].estimatedSecondsRemaining = 0
            downloads[index].updatedAt = .now
            tasks[id] = nil
            updateActivity(for: downloads[index], status: "Complete", progress: 1)
            endActivity(id, after: 2)
            persist()
            scheduleQueuedDownloads()
        case .paused(let id, _):
            guard let index = index(for: id) else { return }
            downloads[index].status = .paused
            downloads[index].updatedAt = .now
            updateActivity(for: downloads[index], status: "Paused", progress: downloads[index].progress ?? 0)
            persist()
        case .failed(let id, let message, _):
            inFlight.remove(id)
            fail(id, message: message)
        }
    }

    private func fail(_ id: UUID, message: String) {
        inFlight.remove(id)
        guard let index = index(for: id) else { return }
        downloads[index].status = .failed
        downloads[index].errorMessage = message
        tasks[id] = nil
        updateActivity(for: downloads[index], status: "Failed", progress: 0)
        endActivity(id, after: 2)
        persist()
        scheduleQueuedDownloads()
    }

    private func performStreamingDownload(_ id: UUID) async {
        guard let index = index(for: id) else { return }
        let entry = downloads[index]
        do {
            let request = URLRequest(
                url: entry.remoteURL,
                cachePolicy: .reloadIgnoringLocalCacheData,
                timeoutInterval: 3_600
            )
            let (byteStream, response) = try await Self.foregroundSession.bytes(for: request)
            guard let httpResponse = response as? HTTPURLResponse else {
                throw URLError(.badServerResponse)
            }
            guard (200..<300).contains(httpResponse.statusCode) else {
                throw URLError(.badServerResponse)
            }
            let expectedBytes = httpResponse.expectedContentLength
            if let currentIndex = index(for: id) {
                downloads[currentIndex].totalBytes = expectedBytes > 0 ? expectedBytes : nil
            }

            let imports = try importsDirectory()
            let destination = uniqueDestination(in: imports, name: entry.fileName)
            let staging = imports.appendingPathComponent(".partial-\(id.uuidString)")
            let received = try await writeStream(byteStream, to: staging, id: id)
            try fileManager.moveItem(at: staging, to: destination)
            markCompleted(id, destination: destination, received: received)
        } catch is CancellationError {
            if let currentIndex = index(for: id), downloads[currentIndex].status != .paused {
                downloads[currentIndex].status = .failed
                downloads[currentIndex].errorMessage = "Download cancelled."
            }
        } catch {
            if let currentIndex = index(for: id) {
                downloads[currentIndex].status = .failed
                downloads[currentIndex].errorMessage = error.localizedDescription
                updateActivity(for: downloads[currentIndex], status: "Failed", progress: 0)
                endActivity(id, after: 2)
            }
        }
        tasks[id] = nil
        inFlight.remove(id)
        persist()
        scheduleQueuedDownloads()
    }

    /// Drains a `URLSession` byte stream into `staging`, reporting smoothed progress every
    /// 64 KiB. Returns the total number of bytes written.
    private func writeStream(
        _ byteStream: URLSession.AsyncBytes,
        to staging: URL,
        id: UUID
    ) async throws -> Int64 {
        guard fileManager.createFile(atPath: staging.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let handle = try FileHandle(forWritingTo: staging)
        defer { try? handle.close() }

        var received = Int64(0)
        var windowStart = Date.now
        var windowBytes = Int64(0)
        var smoothedSpeed = 0.0
        var pending = Data()
        let flushThreshold = 64 * 1_024

        func flush() throws {
            try handle.write(contentsOf: pending)
            received += Int64(pending.count)
            windowBytes += Int64(pending.count)
            pending.removeAll(keepingCapacity: true)
            updateProgress(
                id: id,
                received: received,
                windowStart: windowStart,
                windowBytes: &windowBytes,
                smoothed: &smoothedSpeed
            )
            windowStart = .now
        }

        for try await byte in byteStream {
            try Task.checkCancellation()
            pending.append(byte)
            if pending.count >= flushThreshold {
                try flush()
            }
        }
        if !pending.isEmpty {
            try flush()
        }
        try handle.close()
        return received
    }

    /// Records a finished transfer and closes out its Live Activity.
    private func markCompleted(_ id: UUID, destination: URL, received: Int64) {
        guard let currentIndex = index(for: id) else { return }
        downloads[currentIndex].localURL = destination
        downloads[currentIndex].status = .completed
        downloads[currentIndex].errorMessage = nil
        downloads[currentIndex].bytesReceived = received
        downloads[currentIndex].totalBytes = received
        downloads[currentIndex].estimatedSecondsRemaining = 0
        downloads[currentIndex].updatedAt = .now
        updateActivity(for: downloads[currentIndex], status: "Complete", progress: 1)
        endActivity(id, after: 2)
    }

    private func updateProgress(
        id: UUID,
        received: Int64,
        windowStart: Date,
        windowBytes: inout Int64,
        smoothed: inout Double
    ) {
        guard let currentIndex = index(for: id) else { return }
        let elapsed = max(0.001, Date.now.timeIntervalSince(windowStart))
        let instantaneous = Double(windowBytes) / elapsed
        smoothed = smoothed == 0 ? instantaneous : smoothed * 0.7 + instantaneous * 0.3
        downloads[currentIndex].bytesReceived = received
        downloads[currentIndex].bytesPerSecond = smoothed
        if let total = downloads[currentIndex].totalBytes, total > received, smoothed > 1 {
            downloads[currentIndex].estimatedSecondsRemaining = Double(total - received) / smoothed
        } else if downloads[currentIndex].totalBytes == nil {
            downloads[currentIndex].estimatedSecondsRemaining = nil
        }
        downloads[currentIndex].updatedAt = .now
        windowBytes = 0
    }

    private func importsDirectory() throws -> URL {
        let base: URL
        if let destinationDirectory {
            base = destinationDirectory
        } else if let documents = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first {
            base = documents.appendingPathComponent("Imports", isDirectory: true)
        } else {
            throw CocoaError(.fileNoSuchFile)
        }
        try fileManager.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    private func uniqueDestination(in directory: URL, name: String) -> URL {
        let safeName = URL(fileURLWithPath: name).lastPathComponent
        let candidate = directory.appendingPathComponent(safeName)
        guard fileManager.fileExists(atPath: candidate.path) else { return candidate }
        let stem = candidate.deletingPathExtension().lastPathComponent
        let suffix = candidate.pathExtension
        return directory.appendingPathComponent("\(stem)-\(UUID().uuidString.prefix(8)).\(suffix)")
    }

    private func index(for id: UUID) -> Int? { downloads.firstIndex { $0.id == id } }

    /// Writes the queue to disk immediately — used when the app enters the background.
    public func persistNow() {
        persist()
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(downloads) else { return }
        defaults.set(data, forKey: persistenceKey)
    }

    private func updateActivity(for download: ManagedDownload, status: String, progress: Double) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let attributes = DownloadActivityAttributes(packageName: download.name, downloadID: download.id.uuidString)
        let state = DownloadActivityAttributes.ContentState(progress: progress, status: status)
        Task {
            if let activity = Activity<DownloadActivityAttributes>.activities.first(where: { $0.attributes.downloadID == download.id.uuidString }) {
                await activity.update(ActivityContent(state: state, staleDate: nil))
            } else if status == "Downloading" {
                _ = try? Activity.request(attributes: attributes, content: ActivityContent(state: state, staleDate: nil))
            }
        }
    }

    private func endActivity(_ id: UUID, after seconds: UInt64 = 0) {
        Task {
            if seconds > 0 { try? await Task.sleep(for: .seconds(Int64(seconds))) }
            for activity in Activity<DownloadActivityAttributes>.activities where activity.attributes.downloadID == id.uuidString {
                await activity.end(nil, dismissalPolicy: .after(Date().addingTimeInterval(1)))
            }
        }
    }
}
