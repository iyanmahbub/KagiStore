// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Outcome for one sequential on-device verification check.
public struct AppSelfTestResult: Identifiable, Sendable, Equatable {
    public enum Status: String, Sendable, Equatable {
        case pass = "PASS"
        case warning = "WARN"
        case fail = "FAIL"
    }

    public let id: UUID
    public let name: String
    public let status: Status
    public let elapsedMilliseconds: Int
    public let diagnostic: String

    public init(
        id: UUID = UUID(),
        name: String,
        status: Status,
        elapsedMilliseconds: Int,
        diagnostic: String
    ) {
        self.id = id
        self.name = name
        self.status = status
        self.elapsedMilliseconds = elapsedMilliseconds
        self.diagnostic = diagnostic
    }
}

/// A named asynchronous check. A thrown error becomes a failure with its exact localized diagnostic.
public struct AppSelfTestCheck: Sendable {
    public let name: String
    public let statusOnSuccess: AppSelfTestResult.Status
    public let operation: @Sendable () async throws -> String

    public init(
        name: String,
        statusOnSuccess: AppSelfTestResult.Status = .pass,
        operation: @escaping @Sendable () async throws -> String
    ) {
        self.name = name
        self.statusOnSuccess = statusOnSuccess
        self.operation = operation
    }
}

/// Runs registered diagnostics in order and streams each completed result to its caller.
public actor AppSelfTestRunner {
    private let checks: [AppSelfTestCheck]
    private var isRunning = false

    public init(checks: [AppSelfTestCheck]) {
        self.checks = checks
    }

    public func run() -> AsyncStream<AppSelfTestResult> {
        let (stream, continuation) = AsyncStream.makeStream(of: AppSelfTestResult.self)
        guard !isRunning else {
            continuation.finish()
            return stream
        }
        isRunning = true
        Task {
            await execute(into: continuation)
        }
        return stream
    }

    private func execute(into continuation: AsyncStream<AppSelfTestResult>.Continuation) async {
        defer {
            isRunning = false
            continuation.finish()
        }
        for check in checks {
            let startedAt = ContinuousClock.now
            let result: AppSelfTestResult
            do {
                let diagnostic = try await check.operation()
                let elapsed = startedAt.duration(to: .now).components
                let milliseconds = max(0, Int(elapsed.seconds * 1_000 + elapsed.attoseconds / 1_000_000_000_000_000))
                result = AppSelfTestResult(
                    name: check.name,
                    status: check.statusOnSuccess,
                    elapsedMilliseconds: milliseconds,
                    diagnostic: diagnostic
                )
            } catch {
                let elapsed = startedAt.duration(to: .now).components
                let milliseconds = max(0, Int(elapsed.seconds * 1_000 + elapsed.attoseconds / 1_000_000_000_000_000))
                result = AppSelfTestResult(
                    name: check.name,
                    status: .fail,
                    elapsedMilliseconds: milliseconds,
                    diagnostic: String(reflecting: error)
                )
            }
            continuation.yield(result)
        }
    }
}
