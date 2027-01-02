//
//  InstallRecovery.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// The one next action an operation needs, named at the stage it happened.
///
/// A recovery action is guidance for the user, not a promise by the app: nothing
/// here runs by itself, nothing bypasses a check, and an action is never shown as
/// completed until the operation itself moves forward.
public enum InstallRecoveryAction: String, Codable, Sendable, Hashable, CaseIterable {
    /// Import a pairing record for the device.
    case importPairingRecord
    /// Replace an expired pairing record with a fresh one.
    case renewPairingRecord
    /// Reconnect the transport, or switch to a channel that needs none.
    case reconnectTransport
    /// Sign in again with the Apple Account.
    case retryAuthentication
    /// Request a new verification code and continue.
    case continueTwoFactor
    /// Import or choose a signing certificate.
    case correctSigningIdentity
    /// Choose a provisioning profile that covers the app.
    case correctProfile
    /// Re-sign the package before handing it on again.
    case resignPackage
    /// Submit the operation again.
    case retryInstallation
    /// Check the device's own list before treating the app as absent.
    case reconcileDeviceEvidence
    /// Read the detail and decide; the cause is not known well enough to guess.
    case reviewAttempt

    public var title: String {
        switch self {
        case .importPairingRecord: return "Import a pairing record"
        case .renewPairingRecord: return "Replace the expired pairing record"
        case .reconnectTransport: return "Reconnect, or hand the package off instead"
        case .retryAuthentication: return "Sign in again"
        case .continueTwoFactor: return "Request a new verification code"
        case .correctSigningIdentity: return "Choose a signing certificate"
        case .correctProfile: return "Choose a matching profile"
        case .resignPackage: return "Re-sign the package"
        case .retryInstallation: return "Try the installation again"
        case .reconcileDeviceEvidence: return "Check the device's app list"
        case .reviewAttempt: return "Review the attempt before retrying"
        }
    }

    /// Why the action is the next step, in the user's terms.
    public var rationale: String {
        switch self {
        case .importPairingRecord:
            return "No credential can open a session to this device yet."
        case .renewPairingRecord:
            return "The stored pairing record is no longer current."
        case .reconnectTransport:
            return "The delivery channel is not reachable right now."
        case .retryAuthentication:
            return "The signing session with the account ended or was refused."
        case .continueTwoFactor:
            return "The two-factor step did not complete."
        case .correctSigningIdentity:
            return "Signing has no certificate it can use."
        case .correctProfile:
            return "The profile does not cover this app or this device."
        case .resignPackage:
            return "The signed output did not verify."
        case .retryInstallation:
            return "The last attempt did not reach the device."
        case .reconcileDeviceEvidence:
            return "A device report is the only evidence an app is installed."
        case .reviewAttempt:
            return "This failure has no exact obstacle, so the app will not guess."
        }
    }
}

/// What to do next for one operation, and whether a retry may be offered.
///
/// Retries are bounded by the queue's `RetryPolicy`: the plan only says a retry
/// is eligible while attempts remain, and never for a failure that needs a
/// correction first or a check of the previous attempt.
public struct InstallRecoveryPlan: Equatable, Sendable {
    public let action: InstallRecoveryAction
    /// The exact steps, in order.
    public let steps: [String]
    /// The user has to change something before another attempt can help.
    public let requiresUserAction: Bool
    /// Whether a retry may be offered right now.
    public let retryEligible: Bool
    /// One line about the retry budget, so the limit is visible.
    public let retryNote: String

    public init(
        action: InstallRecoveryAction,
        steps: [String],
        requiresUserAction: Bool,
        retryEligible: Bool,
        retryNote: String
    ) {
        self.action = action
        self.steps = steps
        self.requiresUserAction = requiresUserAction
        self.retryEligible = retryEligible
        self.retryNote = retryNote
    }

    /// The plan for a stopped operation.
    public static func plan(
        for runtimeObstacle: RuntimeInstallObstacle,
        attempts: Int,
        policy: RetryPolicy = RetryPolicy()
    ) -> InstallRecoveryPlan {
        let action = self.action(for: runtimeObstacle.obstacle)
        return make(
            action: action,
            obstacle: runtimeObstacle.obstacle,
            detail: runtimeObstacle.preservedDetail,
            steps: runtimeObstacle.guidance,
            disposition: runtimeObstacle.retryDisposition,
            attempts: attempts,
            policy: policy)
    }

    /// The plan for a lifecycle state that is not waiting on a failure.
    public static func plan(
        for state: InstallOperationState,
        attempts: Int,
        policy: RetryPolicy = RetryPolicy()
    ) -> InstallRecoveryPlan {
        switch state {
        case .awaitingDeviceEvidence, .handedOff, .prepared:
            return InstallRecoveryPlan(
                action: .reconcileDeviceEvidence,
                steps: [
                    "The package left KagiStore; it has not been confirmed on the device.",
                    "Install it from where it was handed off, then list the device's apps to "
                        + "confirm it. Only that report counts.",
                ],
                requiresUserAction: true,
                retryEligible: false,
                retryNote: "A handoff is not installed; no retry is offered until the device "
                    + "answers or you start a new attempt.")
        case .cancelled:
            return InstallRecoveryPlan(
                action: .retryInstallation,
                steps: [
                    "Nothing further was transferred, signed or installed.",
                    "Start a new attempt when ready.",
                ],
                requiresUserAction: false,
                retryEligible: policy.shouldRetry(attempt: attempts),
                retryNote: budgetNote(attempts: attempts, policy: policy))
        case .deviceReported:
            return reconciled(version: nil)
        case .queued, .preparing, .authenticating, .signing, .verifyingPackage, .handingOff:
            return InstallRecoveryPlan(
                action: .reviewAttempt,
                steps: ["The operation is still running."],
                requiresUserAction: false,
                retryEligible: false,
                retryNote: "A retry is only offered once the operation has stopped.")
        case .failed:
            return InstallRecoveryPlan(
                action: .reviewAttempt,
                steps: ["Review the failure detail before starting another attempt."],
                requiresUserAction: true,
                retryEligible: false,
                retryNote: budgetNote(attempts: attempts, policy: policy))
        }
    }

    /// The plan once a device report has settled the operation.
    public static func reconciled(version: String?) -> InstallRecoveryPlan {
        InstallRecoveryPlan(
            action: .reconcileDeviceEvidence,
            steps: [
                version.map { "The device reported version \($0)." }
                    ?? "The device reported the app.",
                "Nothing else is required.",
            ],
            requiresUserAction: false,
            retryEligible: false,
            retryNote: "The device answered; there is nothing to retry.")
    }

    private static func make(
        action: InstallRecoveryAction,
        obstacle: InstallObstacle?,
        detail: String?,
        steps: [String],
        disposition: InstallRetryDisposition,
        attempts: Int,
        policy: RetryPolicy
    ) -> InstallRecoveryPlan {
        let withinBudget = policy.shouldRetry(attempt: attempts)
        let requiresUserAction: Bool
        let eligible: Bool
        switch disposition {
        case .manualRetry:
            requiresUserAction = false
            eligible = withinBudget
        case .afterCorrection:
            requiresUserAction = true
            eligible = false
        case .verifyBeforeRetry:
            requiresUserAction = true
            eligible = false
        }
        var resolvedSteps = steps
        if let detail, !detail.isEmpty,
            !resolvedSteps.contains(where: { $0.contains(detail) })
        {
            resolvedSteps.append("Reported detail: " + detail)
        }
        if obstacle == nil {
            resolvedSteps.append(
                "This failure was not recognised exactly, so no specific cause is claimed.")
        }
        return InstallRecoveryPlan(
            action: action,
            steps: resolvedSteps,
            requiresUserAction: requiresUserAction,
            retryEligible: eligible,
            retryNote: budgetNote(attempts: attempts, policy: policy))
    }

    private static func budgetNote(attempts: Int, policy: RetryPolicy) -> String {
        if policy.shouldRetry(attempt: attempts) {
            return "Attempt \(attempts) of \(policy.maxAttempts)."
        }
        return "No attempts left after \(attempts) of \(policy.maxAttempts); a new "
            + "installation is a separate submission."
    }

    /// The action that matches an obstacle, stage-first and specific.
    public static func action(for obstacle: InstallObstacle?) -> InstallRecoveryAction {
        guard let obstacle else { return .reviewAttempt }
        switch obstacle {
        case .missingPairingRecord: return .importPairingRecord
        case .expiredPairingRecord: return .renewPairingRecord
        case .transportUnavailable, .deviceDisconnected: return .reconnectTransport
        case .authenticationRequired, .authenticationFailed: return .retryAuthentication
        case .twoFactorRejected: return .continueTwoFactor
        case .missingSigningIdentity: return .correctSigningIdentity
        case .missingProfile: return .correctProfile
        case .invalidSignature, .verificationFailed: return .resignPackage
        case .unsupportedCapability: return .reviewAttempt
        case .installationRejected: return .reconcileDeviceEvidence
        case .cancelled, .timedOut: return .retryInstallation
        }
    }
}

/// The identity of one installation target: one package, one device.
///
/// The queue uses this to refuse a second concurrent operation for a package and
/// device that are already being installed. Two attempts at the same pair would
/// fight over the workspace, the identity and the delivery channel, and a user
/// double tap would become two installs.
public struct InstallOperationKey: Hashable, Sendable, CustomStringConvertible {
    public let package: String
    public let device: String

    public init(package: String, device: String) {
        self.package = package
        self.device = device
    }

    /// The key a request belongs to. The bundle identifier is preferred; a
    /// request that does not state one is keyed by its display name.
    public static func key(for request: InstallRequest) -> InstallOperationKey {
        let package = request.expectedBundleIdentifier?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let resolvedPackage =
            (package?.isEmpty == false ? package! : request.displayName.lowercased())
        let device = request.deviceUDID?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let resolvedDevice = (device?.isEmpty == false ? device! : "no-device-selected")
        return InstallOperationKey(package: resolvedPackage, device: resolvedDevice)
    }

    public var description: String { "\(package) on \(device)" }
}
