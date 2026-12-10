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

    private struct Entry: Sendable {
        let message: String
        let timestamp: Date
    }

    private let logger: Logger
    private var capacity: Int
    private var entries: [Entry] = []

    public init(subsystem: String, capacity: Int = 200) {
        logger = Logger(subsystem: subsystem, category: "diagnostics")
        self.capacity = max(1, capacity)
    }

    public func record(_ event: Event) {
        let message = event.rawValue
        logger.info("\(message, privacy: .public)")
        entries.append(Entry(message: message, timestamp: .now))
        trimToCapacity()
    }

    public func snapshot() -> [String] { entries.map(\.message) }

    public func clear() { entries.removeAll() }

    /// Changes the in-memory activity ledger limit and immediately evicts the oldest entries.
    public func setCapacity(_ value: Int) {
        capacity = max(1, value)
        trimToCapacity()
    }

    /// Timestamped export; every fixed event is metadata-free by construction.
    public func timestampedSnapshot() -> [String] {
        let formatter = ISO8601DateFormatter()
        return entries.map { entry in
            "\(formatter.string(from: entry.timestamp)) \(entry.message)"
        }
    }

    private func trimToCapacity() {
        guard entries.count > capacity else { return }
        entries.removeFirst(entries.count - capacity)
    }
}
