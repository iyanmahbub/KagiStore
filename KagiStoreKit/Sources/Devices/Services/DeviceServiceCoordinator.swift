//
//  DeviceServiceCoordinator.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// What one service attempt produced, in a form the caller can record honestly.
///
/// The coordinator deliberately does not own install state: `InstallQueue` already
/// models jobs and their states, and a second enum saying the same thing is how an
/// app ends up telling the user two different stories. What this type adds is the
/// part the queue cannot know — whether a device confirmed the operation, and which
/// capabilities the session actually demonstrated.
public struct DeviceServiceAttempt: Equatable, Sendable {
    public enum Outcome: Equatable, Sendable {
        case installed(bundleIdentifier: String)
        case applications([DeviceApplication])
        case removed(bundleIdentifier: String)
        case profileInstalled(profileIdentifier: String)
        case fileCopied(devicePath: String)
    }

    public let outcome: Outcome
    /// Only what this attempt demonstrated. An install proves the install capability;
    /// nothing else.
    public let observedCapabilities: DeviceRegistry.Capabilities
    public let completedAt: Date

    public init(outcome: Outcome, observedCapabilities: DeviceRegistry.Capabilities, completedAt: Date) {
        self.outcome = outcome
        self.observedCapabilities = observedCapabilities
        self.completedAt = completedAt
    }
}

/// Runs service requests over an authorised channel, with deadlines and cancellation.
///
/// The rules it enforces, all of which exist because the alternative is a UI that
/// says "installed" when a socket closed:
///
/// * Nothing runs without a `DeviceSessionAuthorization`, which cannot be forged.
/// * The response must be the *shape* the request asked for. An `installed` answer to
///   a profile install is a malformed response, not a success.
/// * A timeout or cancellation is a failure with its own error; neither is retried
///   silently.
/// * Progress is reported only at stage boundaries, because this layer has no real
///   byte counts to report. Inventing a percentage would be a nicer lie than no
///   number at all.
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

    /// Sends one request and returns what the device confirmed.
    ///
    /// `onProgress` is called with existing `InstallProgress` values so the caller can
    /// feed the queue it already has.
    public func perform(
        _ request: DeviceServiceRequest,
        onProgress: @Sendable (InstallProgress) -> Void = { _ in }
    ) async throws -> DeviceServiceAttempt {
        try authorization.checkAuthorization(for: request)

        let stage: InstallStage = switch request.operation {
        case .installPackage: .delivering
        case .listApplications: .inspecting
        case .removeApplication: .delivering
        case .installProfile: .delivering
        case .copyFile: .delivering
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

    /// Checks that the device answered the question that was asked.
    static func validated(
        _ response: DeviceServiceResponse, for request: DeviceServiceRequest
    ) throws -> DeviceServiceAttempt.Outcome {
        switch (request.operation, response.payload) {
        case (.installPackage(let expected, _), .installed(let bundleIdentifier)):
            if let expected, expected != bundleIdentifier {
                throw DeviceServiceError.malformedResponse(
                    "installed \(bundleIdentifier), not \(expected)")
            }
            return .installed(bundleIdentifier: bundleIdentifier)
        case (.listApplications, .applications(let applications)):
            // A list with a blank identifier is an answer that cannot be used.
            if applications.contains(where: { $0.bundleIdentifier.trimmingCharacters(in: .whitespaces).isEmpty }) {
                throw DeviceServiceError.malformedResponse("an application has no identifier")
            }
            return .applications(applications)
        case (.removeApplication(let expected), .removed(let bundleIdentifier)):
            if expected != bundleIdentifier {
                throw DeviceServiceError.malformedResponse(
                    "removed \(bundleIdentifier), not \(expected)")
            }
            return .removed(bundleIdentifier: bundleIdentifier)
        case (.installProfile, .profileInstalled(let identifier)):
            if identifier.trimmingCharacters(in: .whitespaces).isEmpty {
                throw DeviceServiceError.malformedResponse("the profile has no identifier")
            }
            return .profileInstalled(profileIdentifier: identifier)
        case (.copyFile(let path, _), .fileCopied(let copied)):
            if path != copied {
                throw DeviceServiceError.malformedResponse("copied to \(copied), not \(path)")
            }
            return .fileCopied(devicePath: copied)
        default:
            throw DeviceServiceError.malformedResponse(
                "answer \(response.payload) does not fit \(request.operation)")
        }
    }

    /// The capability a completed operation actually demonstrated — never the set the
    /// session was authorised for.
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

    /// Runs `operation`, failing with `.timedOut` once `seconds` have passed.
    ///
    /// The losing branch is cancelled rather than abandoned, so a channel that is
    /// still holding a socket is told to stop.
    static func awaitingDeadline<T: Sendable>(
        seconds: TimeInterval,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(max(seconds, 0) * 1_000_000_000))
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
    ///
    /// A failure is recorded by its timestamp alone: `record` never clears a
    /// capability a real session proved, and never grants one on a failed attempt.
    public mutating func record(
        attempt result: DeviceServiceAttempt, for deviceID: String, succeeded: Bool
    ) {
        record(
            attempt: deviceID, at: result.completedAt, succeeded: succeeded,
            observed: succeeded ? result.observedCapabilities : nil)
    }
}
