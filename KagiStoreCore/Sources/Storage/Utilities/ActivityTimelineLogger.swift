// Copyright (c) KagiStore. All rights reserved.

import Foundation
import OSLog

/// Stores bounded, metadata-free diagnostics and writes them to the system log.
public actor KagiLogger {
    /// Fixed diagnostic events prevent credentials and paths entering the buffer.
    public enum Event: String, Sendable {
        case sourceRefreshStarted, sourceRefreshFailed, sourceRefreshCompleted
        case downloadStarted, downloadFailed, downloadCompleted
        case signingStarted, signingFailed, signingCompleted
        case storageCleanupStarted, storageCleanupFailed, storageCleanupCompleted
    }

    private let logger: Logger
    private let capacity: Int
    private var entries: [String] = []

    public init(subsystem: String, capacity: Int = 200) {
        logger = Logger(subsystem: subsystem, category: "diagnostics")
        self.capacity = max(1, capacity)
    }

    public func record(_ event: Event) {
        let message = event.rawValue
        logger.info("\(message, privacy: .public)")
        entries.append(message)
        if entries.count > capacity {
            entries.removeFirst(entries.count - capacity)
        }
    }

    public func snapshot() -> [String] { entries }
    public func clear() { entries.removeAll() }

    /// Timestamped export for the diagnostics sheet and redacted log share sheet.
    public func timestampedSnapshot() -> [String] {
        let formatter = ISO8601DateFormatter()
        let stamp = formatter.string(from: .now)
        return entries.map { "\(stamp) \($0)" }
    }
}
