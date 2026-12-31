//
//  InstallOperationLifecycle.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Where one installation operation is, in the app's own words.
///
/// This is a *view* of the queue's work, not a second queue: `InstallQueue`
/// remains the only scheduler and journal owner, and it publishes one of these
/// per job. The distinctions here are the ones that decide what the screen may
/// claim — a prepared package is not a handoff, a handoff is not an install,
/// and only a device report reaches `deviceReported`.
public enum InstallOperationState: String, Codable, Sendable, Hashable, CaseIterable {
    /// Accepted, waiting for the queue's single worker.
    case queued
    /// Validating, downloading and inspecting inputs.
    case preparing
    /// A sign-in is being continued before signing can run.
    case authenticating
    /// Signing the package.
    case signing
    /// Checking the signed output and its profile before anything leaves the app.
    case verifyingPackage
    /// A signed package exists in the workspace. Nothing has been handed off.
    case prepared
    /// Handing the package to iOS, another app or a files provider.
    case handingOff
    /// The handoff was accepted by its destination. Still not an install.
    case handedOff
    /// Waiting for a device report that names the app and its version.
    case awaitingDeviceEvidence
    /// The device itself reported the app present. The only installed state.
    case deviceReported
    /// Stopped with a stated cause; the operation is kept for review.
    case failed
    /// Stopped on request.
    case cancelled

    /// Ordered position in the forward path. Used only for display sorting.
    public var rank: Int {
        switch self {
        case .queued: return 0
        case .preparing: return 1
        case .authenticating: return 2
        case .signing: return 3
        case .verifyingPackage: return 4
        case .prepared: return 5
        case .handingOff: return 6
        case .handedOff: return 7
        case .awaitingDeviceEvidence: return 8
        case .deviceReported: return 9
        case .failed: return 10
        case .cancelled: return 11
        }
    }

    public var title: String {
        switch self {
        case .queued: return "Queued"
        case .preparing: return "Preparing the package"
        case .authenticating: return "Signing in"
        case .signing: return "Signing"
        case .verifyingPackage: return "Checking the signed package"
        case .prepared: return "Signed package ready"
        case .handingOff: return "Handing off"
        case .handedOff: return "Handed off"
        case .awaitingDeviceEvidence: return "Waiting for the device to report it"
        case .deviceReported: return "Reported installed by the device"
        case .failed: return "Stopped"
        case .cancelled: return "Cancelled"
        }
    }

    /// Work the queue is doing right now.
    public var isInFlight: Bool {
        switch self {
        case .queued, .preparing, .authenticating, .signing, .verifyingPackage, .handingOff:
            return true
        case .prepared, .handedOff, .awaitingDeviceEvidence, .deviceReported, .failed, .cancelled:
            return false
        }
    }

    /// Work is done or stopped; no slot is held.
    public var isSettled: Bool { !isInFlight }

    /// The app may say the app is installed only here.
    public var isDeviceReported: Bool { self == .deviceReported }

    /// Nothing has reached the device.
    public var isLocalOnly: Bool {
        switch self {
        case .queued, .preparing, .authenticating, .signing, .verifyingPackage, .prepared:
            return true
        case .handingOff, .handedOff, .awaitingDeviceEvidence, .deviceReported, .failed, .cancelled:
            return false
        }
    }

    /// Whether `self → next` is a legal step.
    ///
    /// Failure and cancellation are reachable from every unsettled state, and a
    /// failed or cancelled operation can only be restarted from `queued` — it
    /// never jumps straight back into signing or handing off.
    public func canTransition(to next: InstallOperationState) -> Bool {
        guard self != next else { return false }
        switch (self, next) {
        case (.queued, .preparing), (.queued, .authenticating),
            (.preparing, .authenticating), (.preparing, .verifyingPackage), (.preparing, .signing),
            (.preparing, .prepared),
            (.authenticating, .signing),
            (.verifyingPackage, .signing), (.verifyingPackage, .prepared),
            (.signing, .verifyingPackage), (.signing, .prepared),
            (.prepared, .handingOff), (.prepared, .awaitingDeviceEvidence),
            (.handingOff, .handedOff), (.handingOff, .awaitingDeviceEvidence),
            (.handedOff, .awaitingDeviceEvidence),
            (.awaitingDeviceEvidence, .deviceReported),
            (.failed, .queued),
            (.cancelled, .queued):
            return true
        default:
            break
        }
        if next == .failed || next == .cancelled {
            // Stops are reachable from work in flight and from a package that is
            // prepared or handed off, but never from a device report.
            return isInFlight || self == .prepared || self == .handedOff
        }
        return false
    }

    /// The lifecycle step a pipeline progress report belongs to.
    public static func state(for stage: InstallStage) -> InstallOperationState {
        switch stage {
        case .validating, .downloading: return .preparing
        case .inspecting: return .verifyingPackage
        case .signing: return .signing
        case .packaging: return .prepared
        case .delivering: return .handingOff
        case .finished: return .awaitingDeviceEvidence
        }
    }

    /// The lifecycle step the evidence alone justifies.
    public static func state(for evidence: InstallEvidence) -> InstallOperationState {
        switch evidence {
        case .none: return .queued
        case .prepared: return .prepared
        case .handedOff: return .handedOff
        case .installationProxyCompleted: return .awaitingDeviceEvidence
        case .deviceReported: return .deviceReported
        }
    }
}

/// One recorded step in an operation's history. Times and stage names only.
public struct InstallOperationEvent: Equatable, Sendable, Hashable {
    public let at: Date
    public let state: InstallOperationState
    /// Non-secret detail: a stage name, an obstacle title, a file name.
    public let detail: String?

    public init(at: Date, state: InstallOperationState, detail: String? = nil) {
        self.at = at
        self.state = state
        self.detail = detail
    }
}

/// One installation operation as the queue and the screen share it.
///
/// It carries no request, URL, credential or pairing payload. Everything here
/// is safe to log, persist and show: bundle identifier, target device, route
/// name, stage, obstacle case, recovery action, history and the version a
/// device reported.
public struct InstallOperation: Identifiable, Equatable, Sendable {
    /// History is bounded so a retried operation cannot grow without limit.
    public static let historyLimit = 24

    public let id: UUID
    public let title: String
    /// Known from the request when the caller supplied it, or adopted from the
    /// signed result once the package identity is certain.
    public private(set) var bundleIdentifier: String?
    /// The device this operation targets, when one was chosen.
    public let deviceUDID: String?
    /// The route the plan selected, or the delivery channel when none was named.
    public let route: String?
    public let startedAt: Date

    public private(set) var state: InstallOperationState
    public private(set) var evidence: InstallEvidence
    public private(set) var obstacle: RuntimeInstallObstacle?
    public private(set) var recovery: InstallRecoveryPlan?
    public private(set) var history: [InstallOperationEvent]
    public private(set) var deviceReportedVersion: String?
    public private(set) var updatedAt: Date
    /// Attempts started for this operation, including the first.
    public private(set) var attempts: Int

    public init(
        id: UUID,
        title: String,
        bundleIdentifier: String? = nil,
        deviceUDID: String? = nil,
        route: String? = nil,
        startedAt: Date = Date(),
        state: InstallOperationState = .queued,
        evidence: InstallEvidence = .none,
        attempts: Int = 1
    ) {
        self.id = id
        self.title = title
        self.bundleIdentifier = bundleIdentifier
        self.deviceUDID = deviceUDID
        self.route = route
        self.startedAt = startedAt
        self.state = state
        self.evidence = evidence
        self.obstacle = nil
        self.recovery = nil
        self.history = [InstallOperationEvent(at: startedAt, state: state)]
        self.deviceReportedVersion = nil
        self.updatedAt = startedAt
        self.attempts = max(1, attempts)
    }

    /// What the screen may say about whether this app is installed.
    public var report: InstallStateReport { evidence.report }

    /// Whether a retry may be offered right now.
    public var canRetry: Bool { recovery?.retryEligible ?? false }

    /// Moves forward when the transition is legal; returns whether it moved.
    @discardableResult
    public mutating func advance(
        to next: InstallOperationState,
        detail: String? = nil,
        at date: Date = Date()
    ) -> Bool {
        guard state.canTransition(to: next) else { return false }
        state = next
        updatedAt = date
        append(InstallOperationEvent(at: date, state: next, detail: detail))
        return true
    }

    /// Records the evidence a finished stage produced, then the state it allows.
    ///
    /// A prepared package or a handoff can only move the operation to the state
    /// that evidence supports. Neither is allowed to reach `deviceReported`.
    @discardableResult
    public mutating func record(
        evidence newEvidence: InstallEvidence,
        at date: Date = Date()
    ) -> Bool {
        guard case .deviceReported = newEvidence else {
            evidence = newEvidence
            return advance(to: InstallOperationState.state(for: newEvidence), at: date)
        }
        // Device evidence is applied through `recordDeviceReport` only.
        return false
    }

    /// Replaces the recovery plan once the evidence changes what is possible.
    public mutating func updateRecovery(_ plan: InstallRecoveryPlan) {
        recovery = plan
    }

    /// Stops the operation with a stated obstacle and its recovery plan.
    @discardableResult
    public mutating func fail(
        _ runtimeObstacle: RuntimeInstallObstacle,
        recovery plan: InstallRecoveryPlan,
        at date: Date = Date()
    ) -> Bool {
        guard state.canTransition(to: .failed) else { return false }
        obstacle = runtimeObstacle
        recovery = plan
        state = .failed
        updatedAt = date
        append(
            InstallOperationEvent(
                at: date, state: .failed,
                detail: runtimeObstacle.title))
        return true
    }

    /// Stops on request. The obstacle is the cancellation itself, never a guess.
    @discardableResult
    public mutating func cancel(at date: Date = Date()) -> Bool {
        guard state.canTransition(to: .cancelled) else { return false }
        state = .cancelled
        obstacle = RuntimeInstallObstacle(
            obstacle: .cancelled,
            stage: RuntimeInstallObstacle.stage(for: .cancelled),
            summary: "The install was cancelled.",
            guidance: InstallObstacle.cancelled.nextSteps,
            retryDisposition: .manualRetry,
            preservedDetail: nil)
        recovery = InstallRecoveryPlan.plan(
            for: .cancelled, attempts: attempts, policy: RetryPolicy())
        updatedAt = date
        append(InstallOperationEvent(at: date, state: .cancelled, detail: "Cancelled"))
        return true
    }

    /// Starts a fresh attempt. Only a failed or cancelled operation may do this.
    @discardableResult
    public mutating func restart(at date: Date = Date()) -> Bool {
        guard state.canTransition(to: .queued) else { return false }
        attempts += 1
        obstacle = nil
        recovery = nil
        state = .queued
        updatedAt = date
        append(
            InstallOperationEvent(
                at: date, state: .queued, detail: "Attempt \(attempts)"))
        return true
    }

    /// Applies a trusted device report.
    ///
    /// Refused unless the operation is waiting for evidence: a report can finish
    /// an operation, never accelerate one that has not finished handing off.
    @discardableResult
    public mutating func recordDeviceReport(
        bundleIdentifier: String,
        version: String,
        at date: Date = Date()
    ) -> Bool {
        let trimmedVersion = version.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedVersion.isEmpty else { return false }
        guard let expected = self.bundleIdentifier,
            expected == bundleIdentifier
        else { return false }
        guard state.canTransition(to: .deviceReported) else { return false }
        state = .deviceReported
        evidence = .deviceReported(bundleIdentifier: bundleIdentifier, version: trimmedVersion)
        deviceReportedVersion = trimmedVersion
        obstacle = nil
        recovery = InstallRecoveryPlan.reconciled(version: trimmedVersion)
        updatedAt = date
        append(
            InstallOperationEvent(
                at: date, state: .deviceReported,
                detail: "Device reported version \(trimmedVersion)"))
        return true
    }

    /// The device report this listing supports for this operation, if one.
    ///
    /// This is the queue's single gate for `deviceReported`, in one place so a
    /// second caller cannot invent a route. The listing must be complete, name
    /// this operation's own bundle identifier with a non-empty version, and — when
    /// the operation targets a device — belong to that device. Silence is not
    /// success and absence is not failure: both return `nil` here and leave the
    /// operation where it is.
    public func deviceReport(in page: DeviceListingPage) -> (bundleIdentifier: String, version: String)? {
        guard page.isComplete else { return nil }
        guard
            let identifier = bundleIdentifier?
                .trimmingCharacters(in: .whitespacesAndNewlines),
            !identifier.isEmpty
        else { return nil }
        if let device = deviceUDID?.trimmingCharacters(in: .whitespacesAndNewlines),
            !device.isEmpty,
            device.lowercased()
                != page.deviceUDID.trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
        {
            return nil
        }
        guard
            case .deviceReported(let reported, let version)? =
                DeviceInstallEvidence.evidence(in: page)[identifier],
            reported == identifier,
            !version.isEmpty,
            state.canTransition(to: .deviceReported)
        else { return nil }
        return (identifier, version)
    }

    /// Adopts the bundle identity of the signed result.
    ///
    /// A request that did not state its bundle identifier cannot match a device
    /// report later, so the signed result — which names the signed app — is the
    /// one trusted source for it.
    public mutating func adopt(bundleIdentifier: String) {
        guard self.bundleIdentifier == nil else { return }
        let trimmed = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        self.bundleIdentifier = trimmed
    }

    private mutating func append(_ event: InstallOperationEvent) {
        history.append(event)
        if history.count > Self.historyLimit {
            history.removeFirst(history.count - Self.historyLimit)
        }
    }
}
