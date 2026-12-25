//
//  StoreLog.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Severity levels for the shared logger.
public enum LogLevel: Int, Comparable, Codable, Sendable {
    case debug = 0
    case info = 1
    case notice = 2
    case error = 3

    public static func < (lhs: LogLevel, rhs: LogLevel) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public var label: String {
        switch self {
        case .debug: return "DEBUG"
        case .info: return "INFO"
        case .notice: return "NOTICE"
        case .error: return "ERROR"
        }
    }
}

/// A small leveled logger with value redaction.
///
/// Everything that flows through KagiStore — downloads, signing, installs —
/// logs through a single sink so that diagnostics can be exported from
/// Settings without leaking credentials. Redaction runs before formatting:
/// email addresses, bearer tokens, and anything passed to `redacted(_:)` are
/// replaced with a stable placeholder.
public final class StoreLog: @unchecked Sendable {
    /// A single recorded entry, ready for display or export.
    public struct Entry: Codable, Equatable, Sendable {
        public let date: Date
        public let level: LogLevel
        public let category: String
        public let message: String

        public init(date: Date, level: LogLevel, category: String, message: String) {
            self.date = date
            self.level = level
            self.category = category
            self.message = message
        }
    }

    public static let shared = StoreLog()

    private let lock = NSLock()
    private var entries: [Entry] = []
    private let capacity: Int
    private let minimumLevel: LogLevel
    private let sink: (@Sendable (Entry) -> Void)?

    public init(
        minimumLevel: LogLevel = .debug, capacity: Int = 2_000,
        sink: (@Sendable (Entry) -> Void)? = nil
    ) {
        self.minimumLevel = minimumLevel
        self.capacity = capacity
        self.sink = sink
    }

    /// Records a message at the given level.
    public func log(
        _ level: LogLevel, category: String, _ message: String,
        file: String = #fileID, line: Int = #line
    ) {
        guard level >= minimumLevel else { return }
        let entry = Entry(
            date: Date(),
            level: level,
            category: category,
            message: Self.redact("\(message) (\(file):\(line))")
        )
        lock.lock()
        entries.append(entry)
        if entries.count > capacity {
            entries.removeFirst(entries.count - capacity)
        }
        lock.unlock()
        sink?(entry)
    }

    public func debug(_ category: String, _ message: String) {
        log(.debug, category: category, message)
    }

    public func info(_ category: String, _ message: String) {
        log(.info, category: category, message)
    }

    public func notice(_ category: String, _ message: String) {
        log(.notice, category: category, message)
    }

    public func error(_ category: String, _ message: String) {
        log(.error, category: category, message)
    }

    /// Returns a copy of the recorded entries, newest last.
    public func snapshot() -> [Entry] {
        lock.lock()
        defer { lock.unlock() }
        return entries
    }

    /// Renders the log as plain text for sharing in a problem report.
    ///
    /// Entries are already redacted by `StoreLog.redact` when recorded; the
    /// export boundary applies the broader `LogRedactor` as well, because a
    /// shared report can otherwise carry an Apple ID, a source URL, a device
    /// identifier, a team identifier, or a certificate serial.
    public func exportText() -> String {
        let formatter = ISO8601DateFormatter()
        let redactor = LogRedactor()
        return snapshot().map { entry in
            "[\(formatter.string(from: entry.date))] [\(entry.level.label)] "
                + "(\(entry.category)) \(redactor.redact(entry.message))"
        }.joined(separator: "\n")
    }

    /// Clears all recorded entries.
    public func reset() {
        lock.lock()
        entries.removeAll()
        lock.unlock()
    }

    /// Replaces email addresses and token-like values in free text.
    public static func redact(_ text: String) -> String {
        var result = text
        if let email = try? NSRegularExpression(pattern: "[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}") {
            result = email.stringByReplacingMatches(
                in: result, range: NSRange(result.startIndex..., in: result),
                withTemplate: "<redacted-email>"
            )
        }
        if let bearer = try? NSRegularExpression(pattern: "(?i)(bearer|token|password|secret)\\s*[:=]\\s*\\S+") {
            result = bearer.stringByReplacingMatches(
                in: result, range: NSRange(result.startIndex..., in: result),
                withTemplate: "$1=<redacted>"
            )
        }
        return result
    }

    /// Masks an email address for display, keeping the first character and
    /// the domain: `j***n@example.com`.
    public static func maskedEmail(_ email: String) -> String {
        guard let at = email.firstIndex(of: "@"), at > email.startIndex else {
            return "<redacted-email>"
        }
        let local = email[..<at]
        let domain = email[at...]
        return "\(local.prefix(1))***\(local.suffix(1))\(domain)"
    }
}
