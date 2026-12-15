// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Terminal and start events emitted by the download queue for the activity timeline.
public enum DownloadActivityEvent: Sendable {
    case started
    case completed
    case failed
}

/// Lifecycle states exposed by the download queue.
public enum ManagedDownloadStatus: String, Codable, Sendable {
    case queued, wifiDeferred, signingOnly, downloading, paused, completed, failed
}

/// Metadata for one locally managed package transfer, including live progress and ETA.
public struct ManagedDownload: Codable, Identifiable, Hashable, Sendable {
    public let id: UUID
    public let name: String
    public var remoteURL: URL
    public let fileName: String
    public var iconURL: URL?
    public var fallbackURLs: [URL]?
    /// Immutable retry origin; fallback attempts mutate `remoteURL` and consume `fallbackURLs`.
    public var initialRemoteURL: URL?
    public var initialFallbackURLs: [URL]?
    public var expectedSHA256: String?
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

    public init(
        id: UUID = UUID(),
        name: String,
        remoteURL: URL,
        fileName: String? = nil,
        status: ManagedDownloadStatus = .queued,
        iconURL: URL? = nil,
        fallbackURLs: [URL] = [],
        expectedBytes: Int64? = nil,
        expectedSHA256: String? = nil
    ) {
        self.id = id
        self.name = name
        self.remoteURL = remoteURL
        self.fileName = fileName ?? remoteURL.lastPathComponent
        self.iconURL = iconURL
        self.fallbackURLs = fallbackURLs.isEmpty ? nil : fallbackURLs
        self.initialRemoteURL = remoteURL
        self.initialFallbackURLs = fallbackURLs.isEmpty ? nil : fallbackURLs
        self.expectedSHA256 = DownloadIntegrity.normalizedSHA256(expectedSHA256)
        self.status = status
        self.bytesReceived = 0
        self.totalBytes = expectedBytes
        self.bytesPerSecond = 0
        self.estimatedSecondsRemaining = nil
        self.updatedAt = .now
    }

    /// Advances to the next configured repository mirror after a failed attempt.
    @discardableResult
    public mutating func advanceToFallback() -> Bool {
        guard var fallbacks = fallbackURLs, !fallbacks.isEmpty else { return false }
        remoteURL = fallbacks.removeFirst()
        fallbackURLs = fallbacks.isEmpty ? nil : fallbacks
        status = .queued
        errorMessage = nil
        bytesReceived = 0
        totalBytes = nil
        bytesPerSecond = 0
        estimatedSecondsRemaining = nil
        updatedAt = .now
        return true
    }

    /// Restores the primary URL and full fallback list for a fresh user-requested retry.
    public mutating func resetForRetry() {
        remoteURL = initialRemoteURL ?? remoteURL
        fallbackURLs = initialFallbackURLs ?? fallbackURLs
        status = .queued
        errorMessage = nil
        bytesReceived = 0
        totalBytes = nil
        bytesPerSecond = 0
        estimatedSecondsRemaining = nil
        updatedAt = .now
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
        guard let estimatedSecondsRemaining,
              estimatedSecondsRemaining.isFinite,
              estimatedSecondsRemaining >= 0 else {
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
        case .wifiDeferred: "Queued for Wi-Fi"
        case .signingOnly: "Signing"
        case .downloading: "\(speedDescription) · \(etaDescription) left"
        case .paused: "Paused"
        case .completed: "Complete"
        case .failed: errorMessage ?? "Failed"
        }
    }
}

/// Backwards-compatible name for the download lifecycle enum.
public typealias DownloadStatus = ManagedDownloadStatus
