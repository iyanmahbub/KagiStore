//
//  RuntimeObstacleMapping.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// A failure that happened while running, tied back to the obstacle vocabulary
/// the route plan already shows.
///
/// `obstacle` is present only when the failure genuinely names one. When it does
/// not, `obstacle` stays `nil` and the record still tells the truth: which stage
/// stopped, what the app knows, and what to do next. Turning an unknown error
/// into a familiar-looking obstacle would be a lie told in a helpful tone.
public struct RuntimeInstallObstacle: Equatable, Sendable {
    /// The exact obstacle, or `nil` when the failure does not name one.
    public let obstacle: InstallObstacle?
    /// The stage the failure belongs to.
    public let stage: InstallProviderStage
    /// One line, redacted: no account, token or payload text.
    public let summary: String
    /// The exact next steps, taken from the obstacle model where one matched.
    public let guidance: [String]
    /// Whether a plain retry is safe, needs a correction first, or must be
    /// preceded by checking whether the previous attempt already finished.
    public let retryDisposition: InstallRetryDisposition
    /// The original detail, redacted, kept so the cause is not lost.
    public let preservedDetail: String?

    public init(
        obstacle: InstallObstacle?,
        stage: InstallProviderStage,
        summary: String,
        guidance: [String],
        retryDisposition: InstallRetryDisposition,
        preservedDetail: String? = nil
    ) {
        self.obstacle = obstacle
        self.stage = stage
        self.summary = summary
        self.guidance = guidance
        self.retryDisposition = retryDisposition
        self.preservedDetail = preservedDetail
    }

    /// Whether the failure was recognised.
    public var isMapped: Bool { obstacle != nil }

    /// Short heading for a row or a section.
    public var title: String { obstacle?.title ?? "Installation stopped" }

    /// A stable, non-secret identifier for journals and tests.
    public var identifier: String { obstacle?.identifier ?? "unmapped" }

    /// The stage an obstacle belongs to.
    public static func stage(for obstacle: InstallObstacle) -> InstallProviderStage {
        obstacle.stage
    }

    /// The stage a pipeline step belongs to.
    public static func stage(for stage: InstallStage) -> InstallProviderStage {
        switch stage {
        case .validating, .downloading, .inspecting: return .bootstrap
        case .signing, .packaging: return .signing
        case .delivering: return .transport
        case .finished: return .verification
        }
    }
}

/// Turns real pipeline and queue failures into the obstacle vocabulary, without
/// inventing a cause for failures it does not recognise.
public enum InstallObstacleMapper {
    /// The transport's configured timeout. Failure text does not carry a
    /// duration, so the value recorded is the timeout the app actually applies.
    public static let transportTimeoutSeconds: TimeInterval = 120

    // MARK: - Typed failures

    /// Maps a pipeline failure, keeping its stage and its detail.
    public static func map(
        _ failure: InstallFailure,
        at stage: InstallStage
    ) -> RuntimeInstallObstacle {
        let detail = Self.detail(of: failure).map { redacted($0) }
        let obstacle = Self.obstacle(for: failure, detail: detail ?? "")
        return build(
            obstacle: obstacle,
            pipelineStage: stage,
            summary: redacted(failure.errorDescription ?? "The install could not be completed."),
            detail: detail,
            fallbackDisposition: failure.diagnostic(at: stage).retryDisposition)
    }

    /// Maps a target-selection refusal. These are typed, so nothing is guessed.
    public static func map(targetError error: InstallTargetError) -> RuntimeInstallObstacle {
        let obstacle: InstallObstacle?
        switch error {
        case .channelUnavailable(let channel, let reason):
            obstacle =
                channel == .tunnel
                ? .transportUnavailable
                : Self.obstacle(forMessage: reason) ?? .transportUnavailable
        case .noDeviceSelected:
            obstacle = nil
        case .deviceUnknown:
            obstacle = .missingPairingRecord
        case .pairingRequired:
            obstacle = .missingPairingRecord
        case .unsupportedPairingIdentity:
            obstacle = .transportUnavailable
        }
        let detail = redacted(error.errorDescription ?? "")
        return build(
            obstacle: obstacle,
            pipelineStage: .delivering,
            summary: detail.isEmpty ? "The installation target is unavailable." : detail,
            detail: detail.isEmpty ? nil : detail,
            fallbackDisposition: .afterCorrection)
    }

    /// Maps any thrown error, including the queue's own wrapping types.
    public static func map(_ error: Error, at stage: InstallStage) -> RuntimeInstallObstacle {
        if let failure = error as? InstallFailure { return map(failure, at: stage) }
        if let target = error as? InstallTargetError { return map(targetError: target) }
        if error is CancellationError {
            return build(
                obstacle: .cancelled,
                pipelineStage: stage,
                summary: "The install was cancelled.",
                detail: nil,
                fallbackDisposition: .manualRetry)
        }
        if let signing = error as? SigningRunFailure {
            let message =
                signing.failures.last
                ?? signing.errorDescription
                ?? "Signing could not be completed."
            let joined = signing.failures.joined(separator: " ")
            let detail = redacted(message)
            return build(
                obstacle: Self.obstacle(forMessage: joined),
                pipelineStage: stage,
                summary: detail,
                detail: detail,
                fallbackDisposition: .afterCorrection)
        }
        let message = error.localizedDescription
        let detail = redacted(message)
        return build(
            obstacle: Self.obstacle(forMessage: message),
            pipelineStage: stage,
            summary: detail,
            detail: detail,
            fallbackDisposition: stage == .delivering || stage == .finished
                ? .verifyBeforeRetry : .manualRetry)
    }

    // MARK: - Message matching

    /// The ordered rules. First match wins, so the specific phrases come before
    /// the general ones.
    private enum Rule: CaseIterable {
        case cancelled
        case expiredPairing
        case missingPairing
        case twoFactor
        case authenticationNeeded
        case authenticationRejected
        case transport
        case missingIdentity
        case missingProfile
        case invalidSignature
        case verificationFailed
        case timeout
        case disconnection
        case installationRejected
        case unsupportedCapability

        var keywords: [String] {
            switch self {
            case .cancelled:
                return ["cancelled", "canceled", "cancellation"]
            case .expiredPairing:
                return [
                    "expired pairing", "pairing record has expired", "pairing expired",
                    "pairing record expired",
                ]
            case .missingPairing:
                return [
                    "no pairing record", "pairing record is missing", "missing pairing",
                    "pairingrequired", "pair-verify", "pairing record",
                ]
            case .twoFactor:
                return [
                    "two-factor", "two factor", "2fa", "verification code",
                    "authentication code",
                ]
            case .authenticationNeeded:
                return [
                    "not authenticated", "unauthenticated", "sign in again",
                    "session expired", "apple id",
                ]
            case .authenticationRejected:
                return [
                    "authentication failed", "auth failed", "incorrect password",
                    "invalid credentials", "sign-in was refused",
                ]
            case .transport:
                return [
                    "lockdown record", "remote pairing host identity",
                    "no authenticated device-session transport", "transport unavailable",
                    "no transport", "transport",
                ]
            case .missingIdentity:
                return [
                    "no signing identity", "signing identity", "certificate",
                    "no identity", "identity unavailable",
                ]
            case .missingProfile:
                return [
                    "provisioning profile", "no profile", "profile", "entitlement",
                    "keychain-access-groups", "get-task-allow", "app group",
                ]
            case .invalidSignature:
                return ["signature", "codesign", "sealed"]
            case .verificationFailed:
                return [
                    "verification failed", "did not verify", "failed verification",
                    "integrity", "checksum", "sha-256", "digest",
                ]
            case .timeout:
                return ["timed out", "timeout", "timed-out"]
            case .disconnection:
                return [
                    "disconnected", "connection closed", "connection lost", "lost connection",
                    "device went away",
                ]
            case .installationRejected:
                return [
                    "install rejected", "installation rejected", "install failed",
                    "installation failed", "unable to install", "refused the install",
                ]
            case .unsupportedCapability:
                return [
                    "not supported", "unsupported", "not permitted", "capability",
                    "ineligible",
                ]
            }
        }

        func obstacle(detail: String) -> InstallObstacle {
            let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
            switch self {
            case .cancelled:
                return .cancelled
            case .expiredPairing:
                return .expiredPairingRecord
            case .missingPairing:
                return .missingPairingRecord
            case .twoFactor:
                return .twoFactorRejected
            case .authenticationNeeded:
                return .authenticationRequired(
                    step: trimmed.isEmpty ? "the session ended while signing in" : trimmed)
            case .authenticationRejected:
                return .authenticationFailed(
                    trimmed.isEmpty ? "the sign-in was refused" : trimmed)
            case .transport:
                return .transportUnavailable
            case .missingIdentity:
                return .missingSigningIdentity
            case .missingProfile:
                return .missingProfile
            case .invalidSignature:
                return .invalidSignature(trimmed.isEmpty ? "the signature did not verify" : trimmed)
            case .verificationFailed:
                return .verificationFailed(trimmed.isEmpty ? "the package did not verify" : trimmed)
            case .timeout:
                return .timedOut(seconds: InstallObstacleMapper.transportTimeoutSeconds)
            case .disconnection:
                return .deviceDisconnected
            case .installationRejected:
                return .installationRejected(
                    trimmed.isEmpty ? "the device refused the installation" : trimmed)
            case .unsupportedCapability:
                return .unsupportedCapability(
                    trimmed.isEmpty ? "this build cannot perform that step" : trimmed)
            }
        }
    }

    /// The obstacle a failure message names, or `nil` when it names none.
    public static func obstacle(forMessage message: String) -> InstallObstacle? {
        let lowered = message.lowercased()
        guard !lowered.isEmpty else { return nil }
        for rule in Rule.allCases
        where rule.keywords.contains(where: { lowered.contains($0) }) {
            return rule.obstacle(detail: redacted(message))
        }
        return nil
    }

    // MARK: - Redaction

    /// Removes account names, credential values, digests and long payloads from
    /// text that is about to be stored or shown.
    public static func redacted(_ text: String, limit: Int = 240) -> String {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return value }
        value = value.replacingOccurrences(
            of: #"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#,
            with: "<account>", options: .regularExpression)
        value = value.replacingOccurrences(
            of: #"(?i)(password|passcode|token|secret|verification code|2fa code)\s*[:=]?\s*\S+"#,
            with: "$1 <redacted>", options: .regularExpression)
        value = value.replacingOccurrences(
            of: #"\b[0-9a-fA-F]{40,}\b"#, with: "<digest>", options: .regularExpression)
        value = value.replacingOccurrences(
            of: #"[A-Za-z0-9+/]{60,}={0,2}"#, with: "<payload>", options: .regularExpression)
        if value.count > limit {
            value = String(value.prefix(limit)) + "…"
        }
        return value
    }

    // MARK: - Building

    private static func obstacle(
        for failure: InstallFailure,
        detail: String
    ) -> InstallObstacle? {
        switch failure {
        case .cancelled:
            return .cancelled
        case .identityUnavailable:
            return .missingSigningIdentity
        case .profileRejected:
            return obstacle(forMessage: detail) ?? .missingProfile
        case .signingFailed, .deliveryFailed, .downloadFailed, .invalidPackage:
            return obstacle(forMessage: detail)
        case .channelUnavailable:
            return obstacle(forMessage: detail) ?? .transportUnavailable
        }
    }

    /// The detail carried by a typed failure, without the wrapper sentence.
    private static func detail(of failure: InstallFailure) -> String? {
        switch failure {
        case .invalidPackage(let detail), .downloadFailed(let detail),
            .identityUnavailable(let detail), .profileRejected(let detail),
            .signingFailed(let detail), .deliveryFailed(let detail),
            .channelUnavailable(let detail):
            let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        case .cancelled:
            return nil
        }
    }

    /// Canonical disposition for an obstacle, ignoring how it was reached.
    public static func retryDisposition(
        for obstacle: InstallObstacle?,
        at stage: InstallStage
    ) -> InstallRetryDisposition {
        guard let obstacle else {
            return stage == .delivering || stage == .finished
                ? .verifyBeforeRetry : .manualRetry
        }
        switch obstacle {
        case .cancelled, .timedOut, .deviceDisconnected:
            return .manualRetry
        case .installationRejected, .verificationFailed:
            return .verifyBeforeRetry
        case .missingPairingRecord, .expiredPairingRecord, .transportUnavailable,
            .authenticationRequired, .authenticationFailed, .twoFactorRejected,
            .missingSigningIdentity, .missingProfile, .invalidSignature,
            .unsupportedCapability:
            return .afterCorrection
        }
    }

    private static func build(
        obstacle: InstallObstacle?,
        pipelineStage: InstallStage,
        summary: String,
        detail: String?,
        fallbackDisposition: InstallRetryDisposition
    ) -> RuntimeInstallObstacle {
        let stage = obstacle?.stage ?? RuntimeInstallObstacle.stage(for: pipelineStage)
        let guidance: [String]
        if let obstacle {
            guidance = obstacle.nextSteps
        } else {
            guidance = [
                "The attempt stopped during \(pipelineStage.displayName.lowercased()). "
                    + "Nothing was installed.",
                "Check the detail above before deciding whether to retry, and confirm on "
                    + "the device whether anything changed.",
            ]
        }
        return RuntimeInstallObstacle(
            obstacle: obstacle,
            stage: stage,
            summary: summary,
            guidance: guidance,
            retryDisposition: obstacle.map { retryDisposition(for: $0, at: pipelineStage) }
                ?? fallbackDisposition,
            preservedDetail: detail)
    }
}
