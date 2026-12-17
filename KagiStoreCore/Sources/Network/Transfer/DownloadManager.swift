// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Observation
import Storage
import SwiftUI

/// Schedules package and tweak downloads, persists queue state, mirrors active work to
/// Live Activities, and reports speed/ETA for the Downloads console.
@MainActor @Observable
public final class DownloadManager {
    public internal(set) var downloads: [ManagedDownload] = []
    public var activityHandler: (@MainActor @Sendable (DownloadActivityEvent) -> Void)?
    let fileManager: FileManager
    let defaults: UserDefaults
    public private(set) var maximumConcurrentDownloads: Int
    let destinationDirectory: URL?
    @ObservationIgnored var tasks: [UUID: Task<Void, Never>] = [:]
    /// Transfers occupying a concurrency slot. Background transfers are counted here even
    /// though no `Task` outlives `start`, because their slot is released by the terminal event.
    @ObservationIgnored var inFlight: Set<UUID> = []
    @ObservationIgnored var progressSamples: [UUID: (date: Date, bytes: Int64)] = [:]
    let persistenceKey = "managed-downloads-v1"
    /// Background transport so transfers survive app suspension; `nil` falls back to in-process streaming.
    @ObservationIgnored let backgroundTransport: BackgroundDownloadTransport?

    public init(
        fileManager: FileManager = .default,
        defaults: UserDefaults = .standard,
        maximumConcurrentDownloads: Int = 3,
        destinationDirectory: URL? = nil,
        usesBackgroundSession: Bool = true
    ) {
        self.fileManager = fileManager
        self.defaults = defaults
        self.maximumConcurrentDownloads = min(3, max(1, maximumConcurrentDownloads))
        self.destinationDirectory = destinationDirectory
        let stagingRoot = destinationDirectory
            ?? fileManager.temporaryDirectory.appendingPathComponent("KagiDownloads", isDirectory: true)
        self.backgroundTransport = usesBackgroundSession
            ? BackgroundDownloadTransport(stagingDirectory: stagingRoot, fileManager: fileManager)
            : nil
        if let data = defaults.data(forKey: persistenceKey),
           let restored = try? JSONDecoder().decode([ManagedDownload].self, from: data) {
            downloads = restored.map { item in
                var item: ManagedDownload = item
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
                await self?.applyTransportEvent(event)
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

    /// Changes the queue's concurrent transfer limit, clamped to the supported one-to-three range.
    public func setMaximumConcurrentDownloads(_ count: Int) {
        maximumConcurrentDownloads = min(3, max(1, count))
        scheduleQueuedDownloads()
    }

    @discardableResult
    public func enqueue(
        name: String,
        from url: URL,
        fileName: String? = nil,
        iconURL: URL? = nil,
        fallbackURLs: [URL] = [],
        expectedBytes: Int64? = nil,
        expectedSHA256: String? = nil,
        deferredForWiFi: Bool = false
    ) -> UUID {
        var entry = ManagedDownload(
            name: name,
            remoteURL: url,
            fileName: fileName,
            status: deferredForWiFi ? .wifiDeferred : .queued,
            iconURL: iconURL,
            fallbackURLs: fallbackURLs,
            expectedBytes: expectedBytes,
            expectedSHA256: expectedSHA256
        )
        if URL(fileURLWithPath: entry.fileName).pathExtension.isEmpty {
            entry = ManagedDownload(
                id: entry.id,
                name: entry.name,
                remoteURL: entry.remoteURL,
                fileName: "\(entry.fileName).ipa",
                status: entry.status,
                iconURL: entry.iconURL,
                fallbackURLs: entry.fallbackURLs ?? [],
                expectedBytes: entry.totalBytes,
                expectedSHA256: entry.expectedSHA256
            )
        }
        downloads.append(entry)
        persist()
        recordQueueDiagnostic(
            operation: "download-enqueue",
            stage: deferredForWiFi ? "wifi-deferred" : "queued",
            severity: .info,
            summary: deferredForWiFi ? "Download saved for Wi-Fi." : "Download added to the queue.",
            state: ["fileType": URL(fileURLWithPath: entry.fileName).pathExtension.lowercased()]
        )
        scheduleQueuedDownloads()
        return entry.id
    }

    /// Releases a Wi-Fi-deferred item for immediate transfer after user confirmation.
    public func downloadAnyway(_ id: UUID) {
        guard let index = index(for: id), downloads[index].status == .wifiDeferred else { return }
        downloads[index].status = .queued
        downloads[index].updatedAt = .now
        persist()
        recordQueueDiagnostic(
            operation: "download-override",
            stage: "cellular-allowed",
            severity: .warning,
            summary: "User allowed a Wi-Fi-deferred download to continue.",
            state: ["override": "cellular"]
        )
        scheduleQueuedDownloads()
    }

    /// Moves a queued item back to its persisted Wi-Fi-only state.
    public func deferForWiFi(_ id: UUID) {
        guard let index = index(for: id), downloads[index].status == .queued else { return }
        downloads[index].status = .wifiDeferred
        downloads[index].updatedAt = .now
        persist()
        recordQueueDiagnostic(
            operation: "download-defer",
            stage: "wifi-only",
            severity: .info,
            summary: "Queued download was deferred for Wi-Fi."
        )
    }

    /// Retries a failed transfer from its original URL, resetting the full configured fallback list.
    public func retry(_ id: UUID) {
        guard let index = index(for: id), downloads[index].status == .failed else { return }
        downloads[index].resetForRetry()
        persist()
        recordQueueDiagnostic(
            operation: "download-retry",
            stage: "queued",
            severity: .info,
            summary: "Failed download was queued for retry."
        )
        scheduleQueuedDownloads()
    }

    public func pause(_ id: UUID) {
        guard let index = index(for: id),
              downloads[index].status == .downloading || downloads[index].status == .queued else {
            return
        }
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
        recordQueueDiagnostic(
            operation: "download-pause",
            stage: "paused",
            severity: .info,
            summary: "Download was paused."
        )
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
        recordQueueDiagnostic(
            operation: "download-resume",
            stage: "queued",
            severity: .info,
            summary: "Paused download was resumed."
        )
        scheduleQueuedDownloads()
    }

    /// Drops completed queue records whose staged artifact has disappeared, avoiding stale
    /// IPA entries being handed to signing or repeatedly considered for import.
    @discardableResult
    public func removeCompletedDownloadsWithMissingFiles() -> Int {
        let originalCount = downloads.count
        downloads.removeAll { download in
            guard download.status == .completed else { return false }
            guard let localURL = download.localURL else { return true }
            return !fileManager.fileExists(atPath: localURL.path)
        }
        let removedCount = originalCount - downloads.count
        if removedCount > 0 { persist() }
        return removedCount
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
        recordQueueDiagnostic(
            operation: "download-cancel",
            stage: "cancelled",
            severity: .info,
            summary: "Download was cancelled by the user."
        )
        endActivity(id)
        scheduleQueuedDownloads()
    }

    /// Re-queues entries that were mid-transfer when the app was terminated.
    public func resumeInterruptedDownloads() {
        scheduleQueuedDownloads()
    }

    func scheduleQueuedDownloads() {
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
            recordQueueDiagnostic(
                operation: "download-transfer",
                stage: "started",
                severity: .info,
                summary: "Download transfer started.",
                state: ["activeCount": String(inFlight.count), "limit": String(maximumConcurrentDownloads)]
            )
        }
        persist()
    }

    /// Foreground streaming session; used when background transfers are unavailable.
    static let foregroundSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = true
        config.timeoutIntervalForRequest = 3_600
        config.timeoutIntervalForResource = 86_400
        return URLSession(
            configuration: config,
            delegate: ForegroundDownloadRedirectDelegate.shared,
            delegateQueue: nil
        )
    }()

    func performDownload(_ id: UUID) async {
        if let backgroundTransport {
            performBackgroundDownload(id, transport: backgroundTransport)
            // The slot stays held in `inFlight` until the transport reports finished/failed;
            // this placeholder task is done, so drop it to avoid retaining a completed Task.
            tasks[id] = nil
            return
        }
        await performStreamingDownload(id)
    }

    func index(for id: UUID) -> Int? {
        downloads.firstIndex { $0.id == id }
    }

    func recordQueueDiagnostic(
        operation: String,
        stage: String,
        severity: DiagnosticSeverity,
        summary: String,
        errorCode: String? = nil,
        state: [String: String] = [:],
        file: String = #fileID,
        function: String = #function,
        line: UInt = #line
    ) {
        Task {
            await DiagnosticLogger.shared.record(
                domain: .downloads,
                operation: operation,
                stage: stage,
                severity: severity,
                errorCode: errorCode,
                humanSummary: summary,
                state: state,
                file: file,
                function: function,
                line: line
            )
        }
    }

    /// Writes the queue to disk immediately — used when the app enters the background.
    public func persistNow() {
        persist()
    }

    func persist() {
        guard let data = try? JSONEncoder().encode(downloads) else { return }
        defaults.set(data, forKey: persistenceKey)
    }

}
