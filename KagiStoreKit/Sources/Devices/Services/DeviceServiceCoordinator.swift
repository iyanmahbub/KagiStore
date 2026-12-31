//
//  DeviceServiceCoordinator.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// What one service attempt produced, in a form the caller can record honestly.
public struct DeviceServiceAttempt: Equatable, Sendable {
    public enum Outcome: Equatable, Sendable {
        case installed(bundleIdentifier: String)
        case applications([DeviceApplication])
        case removed(bundleIdentifier: String)
        case profileInstalled(profileIdentifier: String)
        case fileCopied(devicePath: String)
    }

    public let outcome: Outcome
    public let observedCapabilities: DeviceRegistry.Capabilities
    public let completedAt: Date

    public init(outcome: Outcome, observedCapabilities: DeviceRegistry.Capabilities, completedAt: Date) {
        self.outcome = outcome
        self.observedCapabilities = observedCapabilities
        self.completedAt = completedAt
    }
}

/// Runs service requests over an authorised channel, with deadlines and cancellation.
public struct DeviceServiceCoordinator: Sendable {
    private let channel: any DeviceServiceChannel
    private let authorization: DeviceSessionAuthorization
    private let now: @Sendable () -> Date

    public init(
        channel: any DeviceServiceChannel,
        authorization: DeviceSessionAuthorization,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.channel = channel
        self.authorization = authorization
        self.now = now
    }

    /// Sends one validated request and returns only what the device confirmed.
    public func perform(
        _ request: DeviceServiceRequest,
        onProgress: @Sendable (InstallProgress) -> Void = { _ in }
    ) async throws -> DeviceServiceAttempt {
        try request.validate()
        try authorization.checkAuthorization(for: request)

        let stage: InstallStage =
            switch request.operation {
            case .installPackage, .removeApplication, .installProfile, .copyFile: .delivering
            case .listApplications: .inspecting
            }
        onProgress(
            InstallProgress(stage: stage, fraction: InstallProgress.fraction(for: stage)))

        let timeout = request.timeout ?? 30
        let response: DeviceServiceResponse
        do {
            response = try await Self.awaitingDeadline(seconds: timeout) { [channel, request] in
                try await channel.send(request)
            }
        } catch let error as DeviceServiceError {
            throw error
        } catch is CancellationError {
            throw DeviceServiceError.cancelled
        } catch {
            throw DeviceServiceError.transportFailure(String(describing: error))
        }

        let outcome = try Self.validated(response, for: request)
        let result = DeviceServiceAttempt(
            outcome: outcome,
            observedCapabilities: Self.capabilities(demonstratedBy: request),
            completedAt: now())
        onProgress(
            InstallProgress(stage: .finished, fraction: InstallProgress.fraction(for: .finished)))
        return result
    }

    // MARK: - Response shape

    static func validated(
        _ response: DeviceServiceResponse, for request: DeviceServiceRequest
    ) throws -> DeviceServiceAttempt.Outcome {
        switch (request.operation, response.payload) {
        case (.installPackage(let expected, _), .installed(let bundleIdentifier)):
            guard DeviceServiceRequest.isValidBundleIdentifier(bundleIdentifier) else {
                throw DeviceServiceError.malformedResponse("the installed bundle identifier is invalid")
            }
            if let expected, expected != bundleIdentifier {
                throw DeviceServiceError.malformedResponse(
                    "installed \\(bundleIdentifier), not \\(expected)")
            }
            return .installed(bundleIdentifier: bundleIdentifier)

        case (.listApplications, .applications(let applications)):
            guard applications.count <= 10_000 else {
                throw DeviceServiceError.malformedResponse("the application list exceeds its limit")
            }
            var identifiers = Set<String>()
            for application in applications {
                guard DeviceServiceRequest.isValidBundleIdentifier(application.bundleIdentifier),
                    identifiers.insert(application.bundleIdentifier).inserted
                else {
                    throw DeviceServiceError.malformedResponse(
                        "the application list contains an invalid or duplicate identifier")
                }
                guard Self.isBoundedDisplayText(application.name, maximumBytes: 256),
                    Self.isBoundedDisplayText(application.version, maximumBytes: 128)
                else {
                    throw DeviceServiceError.malformedResponse("application metadata is invalid")
                }
            }
            return .applications(applications)

        case (.removeApplication(let expected), .removed(let bundleIdentifier)):
            guard DeviceServiceRequest.isValidBundleIdentifier(bundleIdentifier),
                expected == bundleIdentifier
            else {
                throw DeviceServiceError.malformedResponse(
                    "the device did not confirm removal of the requested application")
            }
            return .removed(bundleIdentifier: bundleIdentifier)

        case (.installProfile, .profileInstalled(let identifier)):
            guard Self.isBoundedDisplayText(identifier, maximumBytes: 256),
                !identifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else {
                throw DeviceServiceError.malformedResponse("the profile identifier is invalid")
            }
            return .profileInstalled(profileIdentifier: identifier)

        case (.copyFile(let path, _), .fileCopied(let copied)):
            guard copied == path else {
                throw DeviceServiceError.malformedResponse("the device confirmed a different file path")
            }
            return .fileCopied(devicePath: copied)

        default:
            throw DeviceServiceError.malformedResponse(
                "the answer does not match the requested operation")
        }
    }

    private static func isBoundedDisplayText(_ value: String?, maximumBytes: Int) -> Bool {
        guard let value else { return true }
        return value.utf8.count <= maximumBytes
            && !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
    }

    /// Only capabilities demonstrated by the completed operation are recorded.
    static func capabilities(demonstratedBy request: DeviceServiceRequest) -> DeviceRegistry.Capabilities {
        var capabilities = DeviceRegistry.Capabilities()
        switch request.operation {
        case .installPackage: capabilities.installs = true
        case .installProfile: capabilities.profileInstall = true
        case .copyFile: capabilities.fileTransfer = true
        case .listApplications, .removeApplication: break
        }
        return capabilities
    }

    // MARK: - Deadline

    /// Runs an operation with a bounded deadline. The request contract limits callers
    /// to 0.1...120 seconds; this lower-level guard also protects direct callers.
    static func awaitingDeadline<T: Sendable>(
        seconds: TimeInterval,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        guard seconds.isFinite, seconds >= 0.1, seconds <= 120 else {
            throw DeviceServiceError.invalidRequest("deadline must be between 0.1 and 120 seconds")
        }
        try Task.checkCancellation()
        return try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                throw DeviceServiceError.timedOut(seconds: seconds)
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else {
                throw DeviceServiceError.transportFailure("the operation produced no result")
            }
            return first
        }
    }
}

extension DeviceRegistry {
    /// Records a completed attempt against the device it was made with.
    public mutating func record(
        attempt result: DeviceServiceAttempt, for deviceID: String, succeeded: Bool
    ) {
        record(
            attempt: deviceID, at: result.completedAt, succeeded: succeeded,
            observed: succeeded ? result.observedCapabilities : nil)
    }
}
