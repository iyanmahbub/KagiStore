// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Storage

/// The outcome of validating one repository feed before it is imported.
public struct SourceFeedValidationResult: Equatable, Sendable, Identifiable {
    public let entry: SourceTransferEntry
    public let isValid: Bool
    public let usedMirror: Bool
    public let latencyMilliseconds: Int?
    public let message: String?

    public var id: String { entry.url.absoluteString }

    public init(
        entry: SourceTransferEntry,
        isValid: Bool,
        usedMirror: Bool = false,
        latencyMilliseconds: Int?,
        message: String?
    ) {
        self.entry = entry
        self.isValid = isValid
        self.usedMirror = usedMirror
        self.latencyMilliseconds = latencyMilliseconds
        self.message = message
    }
}

/// Concurrently checks feed reachability, HTTP status, and supported JSON structure.
public struct SourceFeedValidator: Sendable {
    private let parser: SourceFeedParser
    private let session: URLSession

    public init(parser: SourceFeedParser = SourceFeedParser(), session: URLSession = .shared) {
        self.parser = parser
        self.session = session
    }

    public func validate(
        _ entries: [SourceTransferEntry],
        decryptionKey: Data? = nil
    ) async -> [SourceFeedValidationResult] {
        let parser = self.parser
        let session = self.session
        return await withTaskGroup(of: SourceFeedValidationResult.self) { group in
            for entry in entries {
                group.addTask {
                    await Self.validate(
                        entry,
                        decryptionKey: decryptionKey,
                        parser: parser,
                        session: session
                    )
                }
            }
            var results: [SourceFeedValidationResult] = []
            for await result in group { results.append(result) }
            let order = Dictionary(uniqueKeysWithValues: entries.enumerated().map {
                ($0.element.url.absoluteString, $0.offset)
            })
            return results.sorted {
                (order[$0.entry.url.absoluteString] ?? .max)
                    < (order[$1.entry.url.absoluteString] ?? .max)
            }
        }
    }

    private static func validate(
        _ entry: SourceTransferEntry,
        decryptionKey: Data?,
        parser: SourceFeedParser,
        session: URLSession
    ) async -> SourceFeedValidationResult {
        let plan = SourceFeedFetchPlan(primaryURL: entry.url, mirrorURL: entry.mirrorURL)
        var lastMessage = "The feed could not be reached."
        var lastLatency: Int?

        for (index, sourceURL) in plan.endpoints.enumerated() {
            do {
                let requestURL: URL
                if sourceURL.host?.lowercased() == "github.com" {
                    requestURL = try parser.githubReleasesURL(for: sourceURL)
                } else {
                    requestURL = sourceURL
                }
                var request = URLRequest(url: requestURL)
                request.setValue("application/json", forHTTPHeaderField: "Accept")
                request.timeoutInterval = 20
                await DiagnosticLogger.shared.record(
                    domain: .network,
                    operation: "repository-feed",
                    stage: "request-started",
                    severity: .trace,
                    humanSummary: "Fetching repository feed.",
                    state: ["host": requestURL.host ?? "unknown", "endpointIndex": String(index)]
                )
                let clock = ContinuousClock()
                let started = clock.now
                let (data, response) = try await session.data(for: request)
                lastLatency = elapsedMilliseconds(since: started, clock: clock)
                guard let http = response as? HTTPURLResponse else {
                    throw URLError(.badServerResponse)
                }
                await DiagnosticLogger.shared.record(
                    domain: .network,
                    operation: "repository-feed",
                    stage: "http-response",
                    severity: (200..<300).contains(http.statusCode) ? .info : .warning,
                    errorCode: (200..<300).contains(http.statusCode) ? nil : String(http.statusCode),
                    humanSummary: (200..<300).contains(http.statusCode)
                        ? "Repository feed responded."
                        : "Repository feed returned an unsuccessful HTTP status.",
                    state: ["host": requestURL.host ?? "unknown", "httpStatus": String(http.statusCode)]
                )
                guard (200..<300).contains(http.statusCode) else {
                    throw URLError(.badServerResponse)
                }
                guard data.count <= 24 * 1_024 * 1_024 else {
                    lastMessage = "The feed exceeds the 24 MiB validation limit."
                    await DiagnosticLogger.shared.record(
                        domain: .network,
                        operation: "repository-feed",
                        stage: "payload-limit",
                        severity: .warning,
                        humanSummary: "Repository feed exceeded the validation size limit.",
                        state: ["byteCount": String(data.count)]
                    )
                    continue
                }
                let parsed = try parser.parse(
                    data,
                    sourceURL: sourceURL,
                    sourceName: entry.name,
                    decryptionKey: decryptionKey
                )
                await DiagnosticLogger.shared.record(
                    domain: .network,
                    operation: "repository-feed",
                    stage: "decoded",
                    severity: index > 0 ? .warning : .info,
                    humanSummary: index > 0
                        ? "Repository mirror decoded successfully."
                        : "Repository feed decoded successfully.",
                    state: [
                        "host": requestURL.host ?? "unknown",
                        "appCount": String(parsed.apps.count),
                        "durationMilliseconds": String(lastLatency ?? 0),
                        "usedMirror": String(index > 0)
                    ]
                )
                return SourceFeedValidationResult(
                    entry: entry,
                    isValid: true,
                    usedMirror: index > 0,
                    latencyMilliseconds: lastLatency,
                    message: nil
                )
            } catch {
                lastMessage = error.localizedDescription
                let nsError = error as NSError
                let hasNextEndpoint = index + 1 < plan.endpoints.count
                await DiagnosticLogger.shared.record(
                    domain: .network,
                    operation: "repository-feed",
                    stage: hasNextEndpoint ? "mirror-failover" : "failed",
                    severity: hasNextEndpoint ? .warning : .error,
                    errorCode: "\(nsError.domain):\(nsError.code)",
                    humanSummary: hasNextEndpoint
                        ? "Repository request failed; trying the configured mirror."
                        : "Repository request failed after all configured endpoints.",
                    state: [
                        "host": sourceURL.host ?? "unknown",
                        "endpointIndex": String(index),
                        "durationMilliseconds": String(lastLatency ?? 0)
                    ]
                )
            }
        }

        return SourceFeedValidationResult(
            entry: entry,
            isValid: false,
            latencyMilliseconds: lastLatency,
            message: lastMessage
        )
    }

    private static func elapsedMilliseconds(since start: ContinuousClock.Instant, clock: ContinuousClock) -> Int {
        let components = start.duration(to: clock.now).components
        return Int(components.seconds * 1_000)
            + Int(components.attoseconds / 1_000_000_000_000_000)
    }
}
