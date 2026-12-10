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

private struct SourceFeedEndpointResponse {
    let requestURL: URL
    let data: Data
    let statusCode: Int?
    let latencyMilliseconds: Int
}

private struct SourceFeedValidationContext {
    let entry: SourceTransferEntry
    let decryptionKey: Data?
    let parser: SourceFeedParser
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
        let context = SourceFeedValidationContext(entry: entry, decryptionKey: decryptionKey, parser: parser)
        var lastMessage = "The feed could not be reached."
        var lastLatency: Int?

        for (index, sourceURL) in plan.endpoints.enumerated() {
            do {
                let response = try await fetchEndpoint(
                    sourceURL,
                    endpointIndex: index,
                    parser: parser,
                    session: session
                )
                lastLatency = response.latencyMilliseconds
                guard let statusCode = response.statusCode else {
                    throw URLError(.badServerResponse)
                }
                guard (200..<300).contains(statusCode) else {
                    throw URLError(.badServerResponse)
                }
                guard let result = try await parseEndpointResponse(
                    response,
                    sourceURL: sourceURL,
                    endpointIndex: index,
                    context: context
                ) else {
                    lastMessage = "The feed exceeds the 24 MiB validation limit."
                    continue
                }
                return result
            } catch {
                lastMessage = error.localizedDescription
                await recordEndpointFailure(
                    error,
                    sourceURL: sourceURL,
                    endpointIndex: index,
                    hasNextEndpoint: index + 1 < plan.endpoints.count,
                    latencyMilliseconds: lastLatency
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

    private static func parseEndpointResponse(
        _ response: SourceFeedEndpointResponse,
        sourceURL: URL,
        endpointIndex: Int,
        context: SourceFeedValidationContext
    ) async throws -> SourceFeedValidationResult? {
        guard response.data.count <= 24 * 1_024 * 1_024 else {
            await recordPayloadLimit(byteCount: response.data.count)
            return nil
        }
        let parsed = try context.parser.parse(
            response.data,
            sourceURL: sourceURL,
            sourceName: context.entry.name,
            decryptionKey: context.decryptionKey
        )
        await recordDecodedFeed(
            host: response.requestURL.host ?? "unknown",
            appCount: parsed.apps.count,
            endpointIndex: endpointIndex,
            latencyMilliseconds: response.latencyMilliseconds
        )
        return SourceFeedValidationResult(
            entry: context.entry,
            isValid: true,
            usedMirror: endpointIndex > 0,
            latencyMilliseconds: response.latencyMilliseconds,
            message: nil
        )
    }

    private static func fetchEndpoint(
        _ sourceURL: URL,
        endpointIndex: Int,
        parser: SourceFeedParser,
        session: URLSession
    ) async throws -> SourceFeedEndpointResponse {
        let requestURL: URL
        if sourceURL.host?.lowercased() == "github.com" {
            requestURL = try parser.githubReleasesURL(for: sourceURL)
        } else {
            requestURL = sourceURL
        }
        var request = URLRequest(url: requestURL)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 20
        await recordRequestStarted(requestURL, endpointIndex: endpointIndex)
        let clock = ContinuousClock()
        let started = clock.now
        let (data, response) = try await session.data(for: request)
        let latencyMilliseconds = elapsedMilliseconds(since: started, clock: clock)
        let statusCode = (response as? HTTPURLResponse)?.statusCode
        if let statusCode {
            await recordHTTPResponse(requestURL, statusCode: statusCode)
        }
        return SourceFeedEndpointResponse(
            requestURL: requestURL,
            data: data,
            statusCode: statusCode,
            latencyMilliseconds: latencyMilliseconds
        )
    }

    private static func recordRequestStarted(_ url: URL, endpointIndex: Int) async {
        await DiagnosticLogger.shared.record(
            domain: .network,
            operation: "repository-feed",
            stage: "request-started",
            severity: .trace,
            humanSummary: "Fetching repository feed.",
            state: ["host": url.host ?? "unknown", "endpointIndex": String(endpointIndex)]
        )
    }

    private static func recordHTTPResponse(_ url: URL, statusCode: Int) async {
        let isSuccessful = (200..<300).contains(statusCode)
        await DiagnosticLogger.shared.record(
            domain: .network,
            operation: "repository-feed",
            stage: "http-response",
            severity: isSuccessful ? .info : .warning,
            errorCode: isSuccessful ? nil : String(statusCode),
            humanSummary: isSuccessful
                ? "Repository feed responded."
                : "Repository feed returned an unsuccessful HTTP status.",
            state: ["host": url.host ?? "unknown", "httpStatus": String(statusCode)]
        )
    }

    private static func recordPayloadLimit(byteCount: Int) async {
        await DiagnosticLogger.shared.record(
            domain: .network,
            operation: "repository-feed",
            stage: "payload-limit",
            severity: .warning,
            humanSummary: "Repository feed exceeded the validation size limit.",
            state: ["byteCount": String(byteCount)]
        )
    }

    private static func recordDecodedFeed(
        host: String,
        appCount: Int,
        endpointIndex: Int,
        latencyMilliseconds: Int?
    ) async {
        await DiagnosticLogger.shared.record(
            domain: .network,
            operation: "repository-feed",
            stage: "decoded",
            severity: endpointIndex > 0 ? .warning : .info,
            humanSummary: endpointIndex > 0
                ? "Repository mirror decoded successfully."
                : "Repository feed decoded successfully.",
            state: [
                "host": host,
                "appCount": String(appCount),
                "durationMilliseconds": String(latencyMilliseconds ?? 0),
                "usedMirror": String(endpointIndex > 0)
            ]
        )
    }

    private static func recordEndpointFailure(
        _ error: any Error,
        sourceURL: URL,
        endpointIndex: Int,
        hasNextEndpoint: Bool,
        latencyMilliseconds: Int?
    ) async {
        let nsError = error as NSError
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
                "endpointIndex": String(endpointIndex),
                "durationMilliseconds": String(latencyMilliseconds ?? 0)
            ]
        )
    }

    private static func elapsedMilliseconds(since start: ContinuousClock.Instant, clock: ContinuousClock) -> Int {
        let components = start.duration(to: clock.now).components
        return Int(components.seconds * 1_000)
            + Int(components.attoseconds / 1_000_000_000_000_000)
    }
}
