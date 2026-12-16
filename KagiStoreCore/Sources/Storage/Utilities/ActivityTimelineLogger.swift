// Copyright (c) KagiStore. All rights reserved.

import Foundation
import OSLog

/// Outcome category shown on the Home activity timeline.
public enum ActivityTimelineStatus: String, Codable, Sendable {
    case inProgress
    case success
    case failure
}

/// Sanitized event metadata with no paths, account details, or credential content.
public struct ActivityTimelineEntry: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let event: KagiLogger.Event
    public let status: ActivityTimelineStatus
    public let timestamp: Date

    public init(
        id: UUID = UUID(),
        event: KagiLogger.Event,
        status: ActivityTimelineStatus,
        timestamp: Date = .now
    ) {
        self.id = id
        self.event = event
        self.status = status
        self.timestamp = timestamp
    }

    public var title: String {
        switch event {
        case .sourceRefreshStarted: "Source refresh started"
        case .sourceRefreshFailed: "Source refresh failed"
        case .sourceRefreshCompleted: "Source refresh completed"
        case .certificateCheckStarted: "Certificate check started"
        case .certificateCheckFailed: "Certificate check failed"
        case .certificateCheckCompleted: "Certificate check completed"
        case .automaticRenewalStarted: "Automatic renewal started"
        case .automaticRenewalFailed: "Automatic renewal failed"
        case .automaticRenewalCompleted: "Automatic renewal completed"
        case .downloadStarted: "Download started"
        case .downloadFailed: "Download failed"
        case .downloadCompleted: "Download completed"
        case .installationStarted: "Installation started"
        case .installationFailed: "Installation failed"
        case .installationCompleted: "Installation completed"
        case .signingStarted: "Signing started"
        case .signingFailed: "Signing failed"
        case .signingCompleted: "Signing completed"
        case .storageCleanupStarted: "Storage cleanup started"
        case .storageCleanupFailed: "Storage cleanup failed"
        case .storageCleanupCompleted: "Storage cleanup completed"
        }
    }
}

/// Stores bounded, metadata-free diagnostics and writes them to the system log.
public actor KagiLogger {
    /// Fixed diagnostic events prevent credentials and paths entering the buffer.
    public enum Event: String, Codable, CaseIterable, Equatable, Sendable {
        case sourceRefreshStarted
        case sourceRefreshFailed
        case sourceRefreshCompleted
        case certificateCheckStarted
        case certificateCheckFailed
        case certificateCheckCompleted
        case automaticRenewalStarted
        case automaticRenewalFailed
        case automaticRenewalCompleted
        case downloadStarted
        case downloadFailed
        case downloadCompleted
        case installationStarted
        case installationFailed
        case installationCompleted
        case signingStarted
        case signingFailed
        case signingCompleted
        case storageCleanupStarted
        case storageCleanupFailed
        case storageCleanupCompleted

        public var status: ActivityTimelineStatus {
            if rawValue.hasSuffix("Started") { return .inProgress }
            if rawValue.hasSuffix("Failed") { return .failure }
            return .success
        }
    }

    private let logger: Logger
    private let defaults: UserDefaults
    private let storageKey: String
    private var capacity: Int
    private var entries: [ActivityTimelineEntry]

    public init(
        subsystem: String,
        capacity: Int = 200,
        defaultsSuiteName: String? = nil
    ) {
        let defaults = defaultsSuiteName.flatMap { UserDefaults(suiteName: $0) } ?? .standard
        logger = Logger(subsystem: subsystem, category: "diagnostics")
        self.defaults = defaults
        storageKey = "activity-timeline.\(subsystem)"
        self.capacity = max(1, capacity)
        let savedData = defaults.data(forKey: storageKey)
        let restored = savedData.flatMap { try? JSONDecoder().decode([ActivityTimelineEntry].self, from: $0) } ?? []
        entries = Array(restored.suffix(max(1, capacity)))
    }

    public func record(_ event: Event) async {
        logger.info("\(event.rawValue, privacy: .public)")
        entries.append(ActivityTimelineEntry(event: event, status: event.status))
        trimToCapacity()
        persist()
        await DiagnosticLogger.shared.record(
            domain: Self.domain(for: event),
            operation: Self.operation(for: event),
            stage: event.status == .inProgress ? "started" : event.status == .failure ? "failed" : "completed",
            severity: event.status == .failure ? .error : .info,
            humanSummary: ActivityTimelineEntry(event: event, status: event.status).title,
            file: #fileID,
            function: #function,
            line: #line
        )
    }

    private static func domain(for event: Event) -> DiagnosticDomain {
        switch event {
        case .sourceRefreshStarted, .sourceRefreshFailed, .sourceRefreshCompleted: .sources
        case .certificateCheckStarted, .certificateCheckFailed, .certificateCheckCompleted,
             .automaticRenewalStarted, .automaticRenewalFailed, .automaticRenewalCompleted: .certificates
        case .downloadStarted, .downloadFailed, .downloadCompleted: .downloads
        case .installationStarted, .installationFailed, .installationCompleted: .files
        case .signingStarted, .signingFailed, .signingCompleted: .library
        case .storageCleanupStarted, .storageCleanupFailed, .storageCleanupCompleted: .home
        }
    }

    private static func operation(for event: Event) -> String {
        switch event {
        case .sourceRefreshStarted, .sourceRefreshFailed, .sourceRefreshCompleted: "source-refresh"
        case .certificateCheckStarted, .certificateCheckFailed, .certificateCheckCompleted: "certificate-check"
        case .automaticRenewalStarted, .automaticRenewalFailed, .automaticRenewalCompleted: "certificate-renewal"
        case .downloadStarted, .downloadFailed, .downloadCompleted: "download"
        case .installationStarted, .installationFailed, .installationCompleted: "installation"
        case .signingStarted, .signingFailed, .signingCompleted: "signing"
        case .storageCleanupStarted, .storageCleanupFailed, .storageCleanupCompleted: "storage-cleanup"
        }
    }

    /// Returns the newest requested events, or all retained events when no limit is specified.
    public func snapshot(limit: Int? = nil) -> [String] {
        guard let limit else { return entries.map { $0.event.rawValue } }
        return entries.suffix(max(0, limit)).map { $0.event.rawValue }
    }

    public func timelineSnapshot(limit: Int = 50) -> [ActivityTimelineEntry] {
        Array(entries.suffix(max(0, limit)).reversed())
    }

    public func clear() {
        entries.removeAll()
        persist()
    }

    /// Changes the in-memory activity ledger limit and immediately evicts the oldest entries.
    public func setCapacity(_ value: Int) {
        capacity = max(1, value)
        trimToCapacity()
        persist()
    }

    /// Timestamped export; fixed event names are metadata-free by construction.
    public func timestampedSnapshot(limit: Int? = nil) -> [String] {
        let formatter = ISO8601DateFormatter()
        let tail = limit.map { Array(entries.suffix(max(0, $0))) } ?? entries
        return tail.map { entry in
            "\(formatter.string(from: entry.timestamp)) \(entry.event.rawValue)"
        }
    }

    private func trimToCapacity() {
        guard entries.count > capacity else { return }
        entries.removeFirst(entries.count - capacity)
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        defaults.set(data, forKey: storageKey)
    }
}
