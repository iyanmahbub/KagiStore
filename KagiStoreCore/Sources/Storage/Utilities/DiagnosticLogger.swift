// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Functional area recorded by the application diagnostics ledger.
public enum DiagnosticDomain: String, Codable, CaseIterable, Hashable, Sendable {
    case discover
    case library
    case home
    case certificates
    case search
    case settings
    case studio
    case sources
    case updates
    case downloads
    case files
    case games
    case appLifecycle
    case database
    case keychain
    case network
}

/// Importance assigned to a diagnostic event.
public enum DiagnosticSeverity: String, Codable, CaseIterable, Sendable, Comparable {
    case trace
    case info
    case warning
    case error
    case critical

    private var rank: Int {
        switch self {
        case .trace: 0
        case .info: 1
        case .warning: 2
        case .error: 3
        case .critical: 4
        }
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rank < rhs.rank
    }
}

/// Privacy-sanitized record suitable for persistence, export, and live display.
public struct DiagnosticEvent: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let timestamp: Date
    public let domain: DiagnosticDomain
    public let operation: String
    public let stage: String
    public let severity: DiagnosticSeverity
    public let engineUsed: String?
    public let errorCode: String?
    public let humanSummary: String
    public let technicalDetail: String?
    public let sourceFile: String
    public let sourceFunction: String
    public let sourceLine: UInt
    public let state: [String: String]

    public init(
        id: UUID = UUID(),
        timestamp: Date = .now,
        domain: DiagnosticDomain,
        operation: String,
        stage: String,
        severity: DiagnosticSeverity,
        engineUsed: String? = nil,
        errorCode: String? = nil,
        humanSummary: String,
        technicalDetail: String? = nil,
        sourceFile: String,
        sourceFunction: String,
        sourceLine: UInt,
        state: [String: String] = [:]
    ) {
        self.id = id
        self.timestamp = timestamp
        self.domain = domain
        self.operation = DiagnosticRedactor.sanitize(operation)
        self.stage = DiagnosticRedactor.sanitize(stage)
        self.severity = severity
        self.engineUsed = engineUsed.map(DiagnosticRedactor.sanitize)
        self.errorCode = errorCode.map(DiagnosticRedactor.sanitize)
        self.humanSummary = DiagnosticRedactor.sanitize(humanSummary)
        self.technicalDetail = technicalDetail.map(DiagnosticRedactor.sanitize)
        self.sourceFile = DiagnosticRedactor.sanitize(sourceFile)
        self.sourceFunction = DiagnosticRedactor.sanitize(sourceFunction)
        self.sourceLine = sourceLine
        self.state = DiagnosticRedactor.sanitize(state)
    }

    /// Stable millisecond-precision timestamp used by exported and live traces.
    public var timestampText: String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: timestamp)
    }

    /// One-line console representation with no free-form unsanitized content.
    public var consoleLine: String {
        let channel: String
        switch domain {
        case .library: channel = "SIGN"
        case .files, .games: channel = "INSTALL"
        default: channel = domain.rawValue.uppercased()
        }
        return "[\(timestampText)] [\(channel)] [\(severity.rawValue.uppercased())] \(humanSummary)"
    }
}

/// Shared secret and personal-data scrubber used before events reach disk or subscribers.
public enum DiagnosticRedactor {
    private static let sensitiveAssignmentPattern =
        #"(?i)["']?(password|passwd|passphrase|token|authorization|cookie|set-cookie|secret|credential|otp|"#
        + #"verification[_ -]?code|api[_ -]?key|client[_ -]?secret|private[_ -]?key|"#
        + #"srp[_ -]?(?:proof|password)|session(?:[_ -]?token)?)["']?"#
        + #"\s*([=:])\s*("[^"\n]*"|'[^'\n]*'|[^\s,;&]+)"#
    private static let cookieHeaderPattern = #"(?i)(cookie|set-cookie)\s*([=:])\s*[^\n]+"#
    private static let bearerCredentialPattern = #"(?i)\b(bearer|basic)\s+[A-Za-z0-9._~+/-]+=*"#
    private static let urlCredentialPattern = #"(?i)(https?://)[^/@\s]+:[^/@\s]+@"#
    private static let privateKeyBlockPattern =
        #"-----BEGIN [^-]*PRIVATE KEY-----[\s\S]*?-----END [^-]*PRIVATE KEY-----"#
    private static let queryStringPattern = #"(?i)(https?://[^\s?#]+)(?:\?[^\s#]*)"#
    private static let emailAddressPattern = #"(?i)\b[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}\b"#
    private static let localPathPattern = #"(?<![A-Za-z0-9])/(?:Users|private|var|tmp|home)/[^\s,;]+"#
    private static let anisetteHeaderPattern =
        #"(?i)(X-Apple-I-[A-Za-z0-9-]+|anisette(?:[_ -]?[A-Za-z0-9-]+)?)\s*([=:])\s*("[^"\n]*"|'[^'\n]*'|[^\s,;&]+)"#
    private static let fullUDIDPattern = #"(?i)\b[0-9a-f]{40}\b"#

    /// Removes credentials, query strings, PEM keys, UDIDs, and local absolute paths from text.
    public static func sanitize(_ value: String) -> String {
        var output = replacing(privateKeyBlockPattern, in: value, with: "[REDACTED PRIVATE KEY]")
        output = replacing(cookieHeaderPattern, in: output, with: "$1$2[REDACTED]")
        output = replacing(bearerCredentialPattern, in: output, with: "$1 [REDACTED]")
        output = replacing(sensitiveAssignmentPattern, in: output, with: "$1$2[REDACTED]")
        output = replacing(anisetteHeaderPattern, in: output, with: "$1$2[REDACTED]")
        output = replacing(fullUDIDPattern, in: output, with: "[REDACTED UDID]")
        output = replacing(urlCredentialPattern, in: output, with: "$1[REDACTED]@")
        output = replacing(queryStringPattern, in: output, with: "$1?[REDACTED]")
        output = replacing(emailAddressPattern, in: output, with: "[REDACTED EMAIL]")
        output = replacing(localPathPattern, in: output, with: "[LOCAL PATH]")
        return output
    }

    /// Drops secret-looking state keys and sanitizes all values before storage.
    public static func sanitize(_ state: [String: String]) -> [String: String] {
        let sensitiveKeys = [
            "password", "passphrase", "token", "cookie", "secret", "credential", "privatekey",
            "apikey", "clientsecret", "verificationcode", "otp", "proof", "authorization"
        ]
        return state.reduce(into: [:]) { result, entry in
            let key = sanitize(entry.key)
            let normalizedKey = key.lowercased().filter { $0.isLetter || $0.isNumber }
            guard !sensitiveKeys.contains(where: normalizedKey.contains) else {
                result[key] = "[REDACTED]"
                return
            }
            result[key] = sanitize(entry.value)
        }
    }

    private static func replacing(
        _ pattern: String,
        in value: String,
        with replacement: String
    ) -> String {
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return value }
        let range = NSRange(value.startIndex..<value.endIndex, in: value)
        return expression.stringByReplacingMatches(in: value, range: range, withTemplate: replacement)
    }
}

/// Stable preference identifiers shared between the app and diagnostics tests.
public enum DiagnosticPreferences {
    public static let liveInstallConsoleKey = "kagistore.diagnostics.liveInstallConsole"
    public static let liveInstallConsoleDefault = false
}

/// Bounded persistent diagnostic ledger with a rolling JSONL file and live event stream.
public actor DiagnosticLogger {
    public static let shared = DiagnosticLogger()

    private let defaults: UserDefaults
    private let fileManager: FileManager
    private let storageKey: String
    private let fileURL: URL?
    private let rotationLimit: Int
    private let retainedBytesLimit: Int
    private var capacity: Int
    private var entries: [DiagnosticEvent]
    private var subscribers: [UUID: AsyncStream<DiagnosticEvent>.Continuation] = [:]

    public init(
        capacity: Int = 500,
        defaultsSuiteName: String? = nil,
        storageDirectory: URL? = nil,
        fileManager: FileManager = .default,
        rotationLimit: Int = 5 * 1_024 * 1_024,
        retainedBytesLimit: Int = 10 * 1_024 * 1_024
    ) {
        let defaults = defaultsSuiteName.flatMap { UserDefaults(suiteName: $0) } ?? .standard
        self.capacity = max(1, capacity)
        self.defaults = defaults
        self.fileManager = fileManager
        self.rotationLimit = max(1_024, rotationLimit)
        self.retainedBytesLimit = max(0, retainedBytesLimit)
        storageKey = "kagistore.diagnostics.events.v1"
        let directory = storageDirectory ?? fileManager.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first?.appendingPathComponent("KagiStore/Diagnostics", isDirectory: true)
        fileURL = directory?.appendingPathComponent("activity.jsonl")
        let data = defaults.data(forKey: storageKey)
        let restored = data.flatMap { try? JSONDecoder().decode([DiagnosticEvent].self, from: $0) } ?? []
        entries = Array(restored.suffix(max(1, capacity)))
    }

    /// Records a sanitized event, updates the ring, persists it, and broadcasts it to subscribers.
    @discardableResult
    public func record(
        domain: DiagnosticDomain,
        operation: String,
        stage: String,
        severity: DiagnosticSeverity = .info,
        engineUsed: String? = nil,
        errorCode: String? = nil,
        humanSummary: String,
        technicalDetail: String? = nil,
        state: [String: String] = [:],
        file: String = #fileID,
        function: String = #function,
        line: UInt = #line
    ) -> UUID {
        let event = DiagnosticEvent(
            domain: domain,
            operation: operation,
            stage: stage,
            severity: severity,
            engineUsed: engineUsed,
            errorCode: errorCode,
            humanSummary: humanSummary,
            technicalDetail: technicalDetail,
            sourceFile: file,
            sourceFunction: function,
            sourceLine: line,
            state: state
        )
        entries.append(event)
        if entries.count > capacity {
            entries.removeFirst(entries.count - capacity)
        }
        persistSnapshot()
        appendToRollingFile(event)
        for continuation in subscribers.values {
            continuation.yield(event)
        }
        return event.id
    }

    /// Creates an event stream, optionally replaying the current ring before live events.
    public func stream(replayExisting: Bool = true) -> AsyncStream<DiagnosticEvent> {
        let id = UUID()
        let pair = AsyncStream<DiagnosticEvent>.makeStream(bufferingPolicy: .bufferingNewest(500))
        subscribers[id] = pair.continuation
        if replayExisting {
            for event in entries {
                pair.continuation.yield(event)
            }
        }
        pair.continuation.onTermination = { [weak self] _ in
            Task { await self?.removeSubscriber(id) }
        }
        return pair.stream
    }

    public func snapshot(limit: Int? = nil) -> [DiagnosticEvent] {
        guard let limit else { return entries }
        return Array(entries.suffix(max(0, limit)))
    }

    public func clear() {
        entries.removeAll()
        persistSnapshot()
        guard let fileURL else { return }
        try? fileManager.removeItem(at: fileURL)
        for rotatedURL in rotatedFileURLs() { try? fileManager.removeItem(at: rotatedURL) }
    }

    /// Changes the ring capacity and evicts oldest events immediately.
    public func setCapacity(_ value: Int) {
        capacity = max(1, value)
        if entries.count > capacity {
            entries.removeFirst(entries.count - capacity)
            persistSnapshot()
        }
    }

    /// Encodes the current event ring as sanitized pretty-printed JSON.
    public func jsonData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(entries)
    }

    private func removeSubscriber(_ id: UUID) {
        subscribers[id] = nil
    }

    private func persistSnapshot() {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        defaults.set(data, forKey: storageKey)
    }

    private func appendToRollingFile(_ event: DiagnosticEvent) {
        guard let fileURL else { return }
        do {
            try fileManager.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            var line = try encoder.encode(event)
            line.append(0x0A)
            // A single oversized event remains available in the in-memory ring, but must not violate disk bounds.
            guard line.count <= rotationLimit else { return }
            let currentSize = fileSize(at: fileURL)
            if currentSize + line.count > rotationLimit {
                try rotateActiveFile()
            }
            if fileManager.fileExists(atPath: fileURL.path) {
                let handle = try FileHandle(forWritingTo: fileURL)
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: line)
            } else {
                try line.write(to: fileURL, options: [.atomic, .completeFileProtection])
            }
            try pruneRotatedFiles()
        } catch {
            // Diagnostics must not crash or recursively log failures from their own sink.
        }
    }

    private func rotateActiveFile() throws {
        guard let fileURL, fileManager.fileExists(atPath: fileURL.path) else { return }
        for url in rotatedFileURLs().sorted(by: { rotationIndex($0) > rotationIndex($1) }) {
            let existingIndex = rotationIndex(url)
            let destination = fileURL.appendingPathExtension(String(existingIndex + 1))
            if fileManager.fileExists(atPath: destination.path) { try fileManager.removeItem(at: destination) }
            try fileManager.moveItem(at: url, to: destination)
        }
        let newest = fileURL.appendingPathExtension("1")
        if fileManager.fileExists(atPath: newest.path) { try fileManager.removeItem(at: newest) }
        try fileManager.moveItem(at: fileURL, to: newest)
        try pruneRotatedFiles()
    }

    private func pruneRotatedFiles() throws {
        let activeSize = fileURL.map { fileSize(at: $0) } ?? 0
        var total = activeSize
        let rotated = rotatedFileURLs().sorted { rotationIndex($0) > rotationIndex($1) }
        let sizes = rotated.map { url -> (URL, Int) in
            let size = fileSize(at: url)
            total += size
            return (url, size)
        }
        for (url, size) in sizes where total > retainedBytesLimit {
            try fileManager.removeItem(at: url)
            total -= size
        }
    }

    private func fileSize(at url: URL) -> Int {
        guard let attributes = try? fileManager.attributesOfItem(atPath: url.path),
              let size = attributes[.size] as? NSNumber else { return 0 }
        return size.intValue
    }

    private func rotatedFileURLs() -> [URL] {
        guard let fileURL,
              let contents = try? fileManager.contentsOfDirectory(
                  at: fileURL.deletingLastPathComponent(),
                  includingPropertiesForKeys: nil
              ) else { return [] }
        let prefix = fileURL.lastPathComponent + "."
        return contents.filter { url in
            guard url.lastPathComponent.hasPrefix(prefix) else { return false }
            return Int(url.lastPathComponent.dropFirst(prefix.count)) != nil
        }
    }

    private func rotationIndex(_ url: URL) -> Int {
        let suffix = String(url.lastPathComponent.split(separator: ".").last ?? "")
        return Int(suffix) ?? 0
    }

}
