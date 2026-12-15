// Copyright (c) KagiStore. All rights reserved.

import Foundation

extension DownloadManager {
    func performStreamingDownload(_ id: UUID) async {
        guard let downloadIndex = index(for: id) else { return }
        let entry = downloads[downloadIndex]
        activityHandler?(.started)
        var stagedDownload: URL?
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
                throw BackgroundDownloadTransport.TransportError.httpStatus(httpResponse.statusCode)
            }
            let expectedBytes = httpResponse.expectedContentLength
            if let currentIndex = index(for: id) {
                downloads[currentIndex].totalBytes = expectedBytes > 0 ? expectedBytes : nil
            }

            let imports = try importsDirectory()
            let destination = uniqueDestination(in: imports, name: entry.fileName)
            let staging = imports.appendingPathComponent(".partial-\(id.uuidString)")
            stagedDownload = staging
            let received = try await writeStream(byteStream, to: staging, id: id)
            try await DownloadIntegrity.verify(expected: entry.expectedSHA256, fileURL: staging)
            try fileManager.moveItem(at: staging, to: destination)
            stagedDownload = nil
            markCompleted(id, destination: destination, received: received)
            recordQueueDiagnostic(
                operation: "download-transfer",
                stage: "completed",
                severity: .info,
                summary: "Download transfer completed.",
                state: ["byteCount": String(received)]
            )
        } catch is CancellationError {
            if let stagedDownload { try? fileManager.removeItem(at: stagedDownload) }
            handleStreamingCancellation(id)
        } catch {
            if let stagedDownload { try? fileManager.removeItem(at: stagedDownload) }
            handleStreamingFailure(error, id: id)
        }
        tasks[id] = nil
        inFlight.remove(id)
        persist()
        scheduleQueuedDownloads()
    }

    private func handleStreamingCancellation(_ id: UUID) {
        guard let currentIndex = index(for: id), downloads[currentIndex].status != .paused else { return }
        downloads[currentIndex].status = .failed
        downloads[currentIndex].errorMessage = "Download cancelled."
        activityHandler?(.failed)
    }

    private func handleStreamingFailure(_ error: any Error, id: UUID) {
        guard let currentIndex = index(for: id) else { return }
        let nsError = error as NSError
        if downloads[currentIndex].advanceToFallback() {
            recordQueueDiagnostic(
                operation: "download-transfer",
                stage: "mirror-failover",
                severity: .warning,
                summary: "Download failed; trying the next configured mirror.",
                errorCode: "\(nsError.domain):\(nsError.code)"
            )
            updateActivity(for: downloads[currentIndex], status: "Retrying mirror", progress: 0)
            return
        }
        let attemptedEndpointCount = 1 + (
            downloads[currentIndex].initialFallbackURLs
                ?? downloads[currentIndex].fallbackURLs
                ?? []
        ).count
        recordQueueDiagnostic(
            operation: "download-transfer",
            stage: "failed",
            severity: .error,
            summary: "Download failed after all configured mirrors.",
            errorCode: "\(nsError.domain):\(nsError.code)",
            state: [
                "reason": error.localizedDescription,
                "attemptedEndpoints": String(attemptedEndpointCount),
                "lastEndpointHost": downloads[currentIndex].remoteURL.host ?? "unknown"
            ]
        )
        downloads[currentIndex].status = .failed
        downloads[currentIndex].errorMessage = error.localizedDescription
        activityHandler?(.failed)
        updateActivity(for: downloads[currentIndex], status: "Failed", progress: 0)
        endActivity(id, after: 2)
    }

    /// Drains a `URLSession` byte stream into `staging`, reporting smoothed progress every
    /// 64 KiB. Returns the total number of bytes written.
    func writeStream(
        _ byteStream: URLSession.AsyncBytes,
        to staging: URL,
        id: UUID
    ) async throws -> Int64 {
        if fileManager.fileExists(atPath: staging.path) {
            try fileManager.removeItem(at: staging)
        }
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
    func markCompleted(_ id: UUID, destination: URL, received: Int64) {
        guard let currentIndex = index(for: id) else { return }
        downloads[currentIndex].localURL = destination
        downloads[currentIndex].status = .completed
        downloads[currentIndex].errorMessage = nil
        downloads[currentIndex].bytesReceived = received
        downloads[currentIndex].totalBytes = received
        downloads[currentIndex].estimatedSecondsRemaining = 0
        downloads[currentIndex].updatedAt = .now
        activityHandler?(.completed)
        updateActivity(for: downloads[currentIndex], status: "Complete", progress: 1)
        endActivity(id, after: 2)
    }

    func updateProgress(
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

    func importsDirectory() throws -> URL {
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

    /// Folder that receives finished downloads. The app created every file inside it, so the
    /// cleanup rules may delete them.
    public var finishedDownloadsDirectory: URL? {
        try? importsDirectory()
    }

    func uniqueDestination(in directory: URL, name: String) -> URL {
        let safeName = URL(fileURLWithPath: name).lastPathComponent
        let candidate = directory.appendingPathComponent(safeName)
        guard fileManager.fileExists(atPath: candidate.path) else { return candidate }
        let stem = candidate.deletingPathExtension().lastPathComponent
        let suffix = candidate.pathExtension
        return directory.appendingPathComponent("\(stem)-\(UUID().uuidString.prefix(8)).\(suffix)")
    }
}
