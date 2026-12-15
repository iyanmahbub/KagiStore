// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Minimal, local-only summary extracted from an imported Apple crash report.
public struct IncomingCrashLogEntry: Sendable, Equatable, Identifiable {
    public let fileName: String
    public let timestamp: Date
    public let bundleIdentifier: String
    public var id: String { "\(fileName):\(timestamp.timeIntervalSince1970)" }

    public init(fileName: String, timestamp: Date, bundleIdentifier: String) {
        self.fileName = fileName
        self.timestamp = timestamp
        self.bundleIdentifier = bundleIdentifier
    }
}

public enum CrashLogParser {
    public static func parse(data: Data, fileName: String) -> IncomingCrashLogEntry? {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        if let entry = parseIPS(text, fileName: fileName) { return entry }
        return parseLegacy(text, fileName: fileName)
    }

    private static func parseIPS(_ text: String, fileName: String) -> IncomingCrashLogEntry? {
        let dictionaries = text.split(whereSeparator: \.isNewline).compactMap { line -> [String: Any]? in
            guard let data = String(line).data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            return object
        }
        for value in dictionaries {
            let bundleInfo = value["bundleInfo"] as? [String: Any]
            let bundle = (bundleInfo?["CFBundleIdentifier"] as? String)
                ?? (value["bundleIdentifier"] as? String)
                ?? (value["bundle_id"] as? String)
            guard let bundle, !bundle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let timestamp = parseDate(value["timestamp"] ?? value["captureTime"] ?? value["date"]) else {
                continue
            }
            return IncomingCrashLogEntry(fileName: fileName, timestamp: timestamp, bundleIdentifier: bundle)
        }
        return nil
    }

    private static func parseLegacy(_ text: String, fileName: String) -> IncomingCrashLogEntry? {
        let lines = text.split(whereSeparator: \.isNewline).map(String.init)
        let identifier = lines.first(where: { $0.hasPrefix("Identifier:") })?
            .dropFirst("Identifier:".count).trimmingCharacters(in: .whitespacesAndNewlines)
        let rawDate = lines.first(where: { $0.hasPrefix("Date/Time:") })?
            .dropFirst("Date/Time:".count).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let identifier, !identifier.isEmpty, let rawDate, let timestamp = parseDate(rawDate) else { return nil }
        return IncomingCrashLogEntry(fileName: fileName, timestamp: timestamp, bundleIdentifier: identifier)
    }

    private static func parseDate(_ value: Any?) -> Date? {
        if let number = value as? NSNumber {
            let seconds = number.doubleValue
            return Date(timeIntervalSince1970: seconds > 10_000_000_000 ? seconds / 1_000 : seconds)
        }
        guard let string = value as? String else { return nil }
        let iso = ISO8601DateFormatter()
        if let date = iso.date(from: string) { return date }
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = iso.date(from: string) { return date }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        for format in ["yyyy-MM-dd HH:mm:ss.SSS Z", "yyyy-MM-dd HH:mm:ss Z", "yyyy-MM-dd HH:mm:ss"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: string) { return date }
        }
        return nil
    }
}

/// A successful or failed report emitted by an external JIT probe after a network path change.
public struct JITProbeReport: Sendable, Equatable {
    public let passed: Bool
    public let networkRevision: Int
    public let timestamp: Date
    public let bundleIdentifier: String
    public let summary: String

    public init(passed: Bool, networkRevision: Int, timestamp: Date, bundleIdentifier: String, summary: String) {
        self.passed = passed
        self.networkRevision = networkRevision
        self.timestamp = timestamp
        self.bundleIdentifier = bundleIdentifier
        self.summary = summary
    }
}

public enum JITProbeReportParser {
    public static func parse(_ data: Data) -> JITProbeReport? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (object["kind"] as? String)?.caseInsensitiveCompare("jit-probe") == .orderedSame,
              let status = object["status"] as? String,
              let revision = object["networkRevision"] as? Int,
              let bundleIdentifier = object["bundleIdentifier"] as? String,
              let timestampValue = object["timestamp"] as? String,
              let timestamp = ISO8601DateFormatter().date(from: timestampValue) else { return nil }
        let summary = (object["summary"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return JITProbeReport(
            passed: status.caseInsensitiveCompare("passed") == .orderedSame,
            networkRevision: max(0, revision),
            timestamp: timestamp,
            bundleIdentifier: bundleIdentifier,
            summary: summary.flatMap { $0.isEmpty ? nil : $0 } ?? "JIT probe \(status.lowercased())."
        )
    }
}

/// Scans an app-owned incoming directory. It does not upload, share, or retain report contents.
public actor IncomingCrashLogWatcher {
    private let directory: URL
    private let fileManager: FileManager
    private let recentWindow: TimeInterval

    public init(directory: URL, fileManager: FileManager = .default, recentWindow: TimeInterval = 7 * 24 * 60 * 60) {
        self.directory = directory
        self.fileManager = fileManager
        self.recentWindow = max(0, recentWindow)
    }

    public func recentEntries(now: Date = .now) -> [IncomingCrashLogEntry] {
        guard let urls = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        let cutoff = now.addingTimeInterval(-recentWindow)
        return urls.compactMap { url -> IncomingCrashLogEntry? in
            guard ["ips", "crash"].contains(url.pathExtension.lowercased()),
                  let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  values.isRegularFile == true, values.isSymbolicLink != true,
                  let data = try? Data(contentsOf: url, options: [.mappedIfSafe]),
                  let entry = CrashLogParser.parse(data: data, fileName: url.lastPathComponent),
                  entry.timestamp >= cutoff, entry.timestamp <= now.addingTimeInterval(60) else { return nil }
            return entry
        }
        .sorted { $0.timestamp > $1.timestamp }
    }
}
