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

    public init(
        id: UUID = UUID(),
        name: String,
        remoteURL: URL,
        fileName: String? = nil,
        status: ManagedDownloadStatus = .queued
    ) {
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
        case .downloading: "\(speedDescription) · \(etaDescription) left"
        case .paused: "Paused"
        case .completed: "Complete"
        case .failed: errorMessage ?? "Failed"
        }
    }
}

/// Backwards-compatible name for the download lifecycle enum.
public typealias DownloadStatus = ManagedDownloadStatus
