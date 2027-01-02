//
//  AppDiagnosticLogger.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// The filter buckets the in-app diagnostic screen offers.
///
/// One record can belong to more than one bucket: an error raised while talking
/// to the developer portal is both an error and an Apple ID/portal record, and
/// hiding it from either filter would make the filter lie. `all` is the absence
/// of a filter, not a bucket.
public enum DiagnosticCategory: String, CaseIterable, Codable, Sendable, Identifiable {
    case errors
    case signing
    case appleIDPortal
    case imports
    case network
    case installation
    case all

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .all: "All"
        case .errors: "Errors"
        case .signing: "Signing"
        case .appleIDPortal: "Apple ID & Portal"
        case .imports: "Imports"
        case .network: "Network"
        case .installation: "Installation"
        }
    }

    public var systemImage: String {
        switch self {
        case .all: "list.bullet.rectangle"
        case .errors: "exclamationmark.triangle"
        case .signing: "signature"
        case .appleIDPortal: "person.badge.key"
        case .imports: "square.and.arrow.down"
        case .network: "network"
        case .installation: "arrow.down.to.line"
        }
    }

    /// The buckets a log line belongs to, before the error rule is applied.
    ///
    /// Classification reads the category the writer chose, which is the only
    /// signal available for lines that were already recorded. It is a substring
    /// match on purpose: writers use `signing`, `portal`, `imports` and friends
    /// today, and a strict table would silently drop a new one.
    static func buckets(forCategory category: String, level: LogLevel) -> Set<DiagnosticCategory> {
        let lowered = category.lowercased()
        var buckets: Set<DiagnosticCategory> = []
        if level == .error { buckets.insert(.errors) }
        if lowered.contains("sign") || lowered.contains("certificate")
            || lowered.contains("identity") || lowered.contains("provision")
            || lowered.contains("ocsp")
        {
            buckets.insert(.signing)
        }
        if lowered.contains("portal") || lowered.contains("apple") || lowered.contains("anisette")
            || lowered.contains("grandslam") || lowered.contains("account")
        {
            buckets.insert(.appleIDPortal)
        }
        if lowered.contains("import") || lowered.contains("library") || lowered.contains("ipa")
            || lowered.contains("archive") || lowered.contains("package")
        {
            buckets.insert(.imports)
        }
        if lowered.contains("network") || lowered.contains("http") || lowered.contains("download")
            || lowered.contains("source")
        {
            buckets.insert(.network)
        }
        if lowered.contains("install") || lowered.contains("device")
            || lowered.contains("pairing") || lowered.contains("transport")
        {
            buckets.insert(.installation)
        }
        return buckets
    }
}

/// One line of the in-app diagnostic log.
public struct DiagnosticRecord: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public let date: Date
    public let level: LogLevel
    /// The writer's own category, kept verbatim so a line never loses context.
    public let category: String
    public let buckets: Set<DiagnosticCategory>
    public let message: String

    public init(
        id: UUID = UUID(),
        date: Date,
        level: LogLevel,
        category: String,
        message: String
    ) {
        self.id = id
        self.date = date
        self.level = level
        self.category = category
        self.buckets = DiagnosticCategory.buckets(forCategory: category, level: level)
        self.message = message
    }

    /// `2026-12-27T20:53:17Z`, so an exported log sorts and compares.
    public var timestamp: String { date.ISO8601Format() }

    /// The exported shape of one line.
    public var line: String { "\(timestamp) \(level.label) [\(category)] \(message)" }

    public func matches(_ filter: DiagnosticCategory) -> Bool {
        filter == .all || buckets.contains(filter)
    }
}

/// The persistent, redacted log the app can show and export.
///
/// `StoreLog` is the writers' sink; this is the screen's view of it. Entries are
/// copied in, classified once, redacted once, and kept in a bounded ring that
/// survives relaunches in a small JSON-lines file. Ingest is idempotent, so the
/// screen can hand the logger the same snapshot twice without duplicating lines.
public actor AppDiagnosticLogger {
    public static let shared = AppDiagnosticLogger()

    private let capacity: Int
    private let maximumMessageCharacters = 4_096
    private let maximumCategoryCharacters = 96
    private let maximumPersistedBytes = 64 * 1_024 * 1_024
    private var storageURL: URL?
    private var records: [DiagnosticRecord] = []
    private var seenKeys: [String] = []
    private var seen: Set<String> = []
    private var didLoad = false

    /// Keys kept for de-duplication. Two extra copies of the ring is enough to
    /// cover a snapshot that overlaps the previous one.
    private var seenCapacity: Int { capacity * 3 }

    public init(capacity: Int = 2_000, storageURL: URL? = nil) {
        self.capacity = max(64, capacity)
        self.storageURL = storageURL
    }

    /// Points the ring at its file and loads whatever a previous launch kept.
    public func configure(storageURL: URL) {
        self.storageURL = storageURL
        loadIfNeeded()
        // Persist entries emitted before the application support URL was known.
        flush()
    }

    /// Records one line. Secrets are redacted before the line is stored, so an
    /// export can be shared without a second look.
    @discardableResult
    public func record(
        _ level: LogLevel,
        _ category: String,
        _ message: String,
        date: Date = .now
    ) -> DiagnosticRecord {
        loadIfNeeded()
        let record = DiagnosticRecord(
            date: date,
            level: level,
            category: Self.bounded(category, to: maximumCategoryCharacters),
            message: StoreLog.redact(Self.bounded(message, to: maximumMessageCharacters)))
        append(record)
        flush()
        return record
    }

    /// Copies new `StoreLog` entries in and returns how many were appended.
    @discardableResult
    public func ingest(_ entries: [StoreLog.Entry]) -> Int {
        loadIfNeeded()
        var appended = 0
        for entry in entries where !seen.contains(Self.key(for: entry)) {
            append(
                DiagnosticRecord(
                    date: entry.date,
                    level: entry.level,
                    category: Self.bounded(entry.category, to: maximumCategoryCharacters),
                    message: StoreLog.redact(Self.bounded(entry.message, to: maximumMessageCharacters))))
            appended += 1
        }
        if appended > 0 { flush() }
        return appended
    }

    public func snapshot() -> [DiagnosticRecord] { records }

    public func snapshot(matching filter: DiagnosticCategory) -> [DiagnosticRecord] {
        records.filter { $0.matches(filter) }
    }

    public func counts() -> [DiagnosticCategory: Int] {
        var counts: [DiagnosticCategory: Int] = [:]
        for filter in DiagnosticCategory.allCases {
            counts[filter] = filter == .all ? records.count : records.filter { $0.matches(filter) }.count
        }
        return counts
    }

    /// The whole log as text. `all` is the default because an export that quietly
    /// drops lines is the bug report that cannot be reproduced.
    public func exportText(matching filter: DiagnosticCategory = .all) -> String {
        let header = "KagiStore diagnostics — \(records.count) line(s), filter: \(filter.title)"
        let body =
            records
            .filter { $0.matches(filter) }
            .map(\.line)
            .joined(separator: "\n")
        return body.isEmpty ? header + "\n(no matching lines)" : header + "\n" + body
    }

    public func clear() {
        records.removeAll()
        seenKeys.removeAll()
        seen.removeAll()
        flush()
    }

    // MARK: - Ring

    private func append(_ record: DiagnosticRecord) {
        records.append(record)
        remember(Self.key(for: record))
        if records.count > capacity {
            records.removeFirst(records.count - capacity)
        }
    }

    private func remember(_ key: String) {
        seen.insert(key)
        seenKeys.append(key)
        if seenKeys.count > seenCapacity {
            let overflow = seenKeys.count - seenCapacity
            for key in seenKeys.prefix(overflow) where !seenKeys.suffix(seenCapacity).contains(key) {
                seen.remove(key)
            }
            seenKeys.removeFirst(overflow)
        }
    }

    // MARK: - Persistence

    private static func bounded(_ value: String, to maximumCharacters: Int) -> String {
        String(value.prefix(maximumCharacters))
    }

    private func key(for entry: StoreLog.Entry) -> String {
        let category = Self.bounded(entry.category, to: maximumCategoryCharacters)
        let message = StoreLog.redact(Self.bounded(entry.message, to: maximumMessageCharacters))
        return "\(entry.date.timeIntervalSince1970)|\(entry.level.rawValue)|\(category)|\(message)"
    }

    private static func key(for record: DiagnosticRecord) -> String {
        "\(record.date.timeIntervalSince1970)|\(record.level.rawValue)|\(record.category)|\(record.message)"
    }

    private func loadIfNeeded() {
        // A logger may receive records before the application-support URL is
        // known. Do not consume the one-time load gate until a real URL exists;
        // configure(storageURL:) must still be able to merge the previous launch.
        guard !didLoad, let storageURL else { return }
        didLoad = true
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: storageURL.path),
            let size = attributes[.size] as? NSNumber,
            size.int64Value >= 0, size.int64Value <= Int64(maximumPersistedBytes),
            let data = try? Data(contentsOf: storageURL),
            !data.isEmpty
        else {
            // Refuse an unexpectedly large or unreadable log instead of loading
            // an unbounded file into memory during app startup.
            return
        }
        let decoder = JSONDecoder()
        let loaded = data.split(separator: UInt8(ascii: "\n")).compactMap {
            try? decoder.decode(DiagnosticRecord.self, from: Data($0))
        }
        for record in loaded {
            let key = Self.key(for: record)
            guard !seen.contains(key) else { continue }
            append(record)
        }
    }

    private func flush() {
        guard let storageURL else { return }
        let data =
            records
            .map { (try? JSONEncoder().encode($0)).flatMap { String(data: $0, encoding: .utf8) } }
            .compactMap { $0 }
            .joined(separator: "\n")
        do {
            try FileManager.default.createDirectory(
                at: storageURL.deletingLastPathComponent(),
                withIntermediateDirectories: true)
            try Data(data.utf8).write(to: storageURL, options: .atomic)
        } catch {
            // A log that cannot be written must never break the action that was
            // being logged; the in-memory ring still holds the lines.
        }
    }
}
