// Copyright (c) KagiStore. All rights reserved.

import Foundation

extension DownloadManager {
    /// Hands the transfer to the background session; callbacks arrive through the queue handler.
    func performBackgroundDownload(_ id: UUID, transport: BackgroundDownloadTransport) {
        guard let index = index(for: id) else { return }
        let entry = downloads[index]
        activityHandler?(.started)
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
    func applyTransportEvent(_ event: BackgroundDownloadTransport.Event) async {
        switch event {
        case .progress(let id, let received, let expected):
            applyProgress(id, received: received, expected: expected)
        case .finished(let id, let fileURL):
            await completeBackgroundDownload(id, fileURL: fileURL)
        case .paused(let id, _):
            pauseBackgroundDownload(id)
        case .failed(let id, let message, _):
            fail(id, message: message)
        }
    }

    private func applyProgress(_ id: UUID, received: Int64, expected: Int64?) {
        guard let index = index(for: id) else { return }
        if let expected { downloads[index].totalBytes = expected }
        let now = Date.now
        if let previous = progressSamples[id] {
            let elapsed = max(0.001, now.timeIntervalSince(previous.date))
            let instantaneous = Double(max(0, received - previous.bytes)) / elapsed
            let previousRate = downloads[index].bytesPerSecond
            downloads[index].bytesPerSecond = previousRate == 0
                ? instantaneous
                : previousRate * 0.7 + instantaneous * 0.3
        }
        progressSamples[id] = (now, received)
        downloads[index].bytesReceived = received
        if let total = downloads[index].totalBytes, total > received,
           downloads[index].bytesPerSecond > 1 {
            downloads[index].estimatedSecondsRemaining =
                Double(total - received) / downloads[index].bytesPerSecond
        }
        downloads[index].updatedAt = now
        updateActivity(for: downloads[index], status: "Downloading", progress: downloads[index].progress ?? 0.05)
    }

    private func completeBackgroundDownload(_ id: UUID, fileURL: URL) async {
        inFlight.remove(id)
        progressSamples[id] = nil
        guard let index = index(for: id) else {
            tasks[id] = nil
            persist()
            scheduleQueuedDownloads()
            return
        }
        do {
            try await DownloadIntegrity.verify(expected: downloads[index].expectedSHA256, fileURL: fileURL)
        } catch {
            try? fileManager.removeItem(at: fileURL)
            fail(id, message: error.localizedDescription)
            return
        }
        downloads[index].localURL = fileURL
        downloads[index].status = .completed
        downloads[index].errorMessage = nil
        downloads[index].bytesReceived = downloads[index].totalBytes ?? downloads[index].bytesReceived
        downloads[index].estimatedSecondsRemaining = 0
        downloads[index].updatedAt = .now
        tasks[id] = nil
        activityHandler?(.completed)
        recordQueueDiagnostic(
            operation: "download-transfer",
            stage: "completed",
            severity: .info,
            summary: "Background download transfer completed.",
            state: ["byteCount": String(downloads[index].bytesReceived)]
        )
        updateActivity(for: downloads[index], status: "Complete", progress: 1)
        endActivity(id, after: 2)
        persist()
        scheduleQueuedDownloads()
    }

    private func pauseBackgroundDownload(_ id: UUID) {
        guard let index = index(for: id) else { return }
        downloads[index].status = .paused
        downloads[index].updatedAt = .now
        updateActivity(for: downloads[index], status: "Paused", progress: downloads[index].progress ?? 0)
        persist()
    }

    func fail(_ id: UUID, message: String) {
        inFlight.remove(id)
        progressSamples[id] = nil
        guard let index = index(for: id) else { return }
        if downloads[index].advanceToFallback() {
            tasks[id] = nil
            backgroundTransport?.cancel(id: id)
            recordQueueDiagnostic(
                operation: "download-transfer",
                stage: "mirror-failover",
                severity: .warning,
                summary: "Background download failed; trying the next configured mirror.",
                state: ["reason": message]
            )
            updateActivity(for: downloads[index], status: "Retrying mirror", progress: 0)
            persist()
            scheduleQueuedDownloads()
            return
        }
        let attemptedEndpointCount = 1 + (
            downloads[index].initialFallbackURLs
                ?? downloads[index].fallbackURLs
                ?? []
        ).count
        recordQueueDiagnostic(
            operation: "download-transfer",
            stage: "failed",
            severity: .error,
            summary: "Background download failed after all configured mirrors.",
            state: [
                "reason": message,
                "attemptedEndpoints": String(attemptedEndpointCount),
                "lastEndpointHost": downloads[index].remoteURL.host ?? "unknown"
            ]
        )
        downloads[index].status = .failed
        downloads[index].errorMessage = message
        tasks[id] = nil
        activityHandler?(.failed)
        updateActivity(for: downloads[index], status: "Failed", progress: 0)
        endActivity(id, after: 2)
        persist()
        scheduleQueuedDownloads()
    }
}
