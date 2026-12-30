//
//  InstallTypes.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// A request to get a package onto the device.
public struct InstallRequest: Sendable {
    /// Where the package comes from.
    public enum Source: Sendable {
        /// A remote download (source feed or direct link).
        case remote(URL)
        /// A package already on disk, for example a Files import.
        case local(URL)
    }

    /// How the signed package reaches the device.
    public enum Channel: String, Codable, Sendable {
        /// Through the loopback tunnel to this device's services.
        case tunnel
        /// Through an `itms-services` manifest handoff.
        case ota
        /// Exported to Files for manual installation.
        case export
    }

    public let source: Source
    public let channel: Channel
    /// Signing identity; when `nil` the pipeline picks the configured
    /// default from the identity store.
    public let identityReference: String?
    /// Extra entitlements to request when the profile allows them.
    public let entitlementOverrides: EntitlementOverrides
    /// Ask for the increased-memory-limit capability.
    public let increaseMemoryLimit: Bool
    /// Where a downloaded or exported package should land.
    public let workspaceDirectory: URL
    /// Target device identifier used to enforce provisioning-profile device scope.
    public let deviceUDID: String?
    /// Metadata and file edits applied to the bundle before signing.
    public let edits: PackageEditOptions?
    /// Tweak payloads (dylibs, frameworks, debs) injected before signing.
    public let injections: [URL]
    /// Where injected payloads are placed and linked.
    public let injectionOptions: InjectionOptions
    /// App-group subset to keep when the profile grants several.
    public let appGroups: Set<String>?
    /// Feed-published integrity metadata applied to remote package transfers.
    public let expectedChecksum: String?
    public let expectedSize: Int64?
    /// Optional identity assertion for a selected source release. The pipeline
    /// checks it against the inspected archive before signing or delivery.
    public let expectedBundleIdentifier: String?
    public let expectedVersion: String?
    /// Optional preset attribution for non-secret signing history.
    public let signingPresetID: UUID?
    public let signingPresetName: String?
    /// Safe display-only filename preserved when an imported package is staged.
    public let displayNameOverride: String?
    /// Groups batch queue members for accurate partial-completion summaries.
    public let signingBatchID: UUID?
    /// Stable logical IPA identifier shared by explicit retry attempts.
    public let signingBatchItemID: UUID?
    /// Optional immutable per-job signer policy captured when the user queued it.
    public let signingPolicy: SigningPolicySnapshot?
    /// User-reviewed profile UUID by target bundle identifier. This is a
    /// preference only; the signing pipeline revalidates every selection.
    public let profileAssignments: [String: String]
    /// SHA-256 of the inspected local package, preventing stale diagnostic
    /// context from being applied if those source bytes changed before queueing.
    public let expectedSourceSHA256: String?

    public init(
        source: Source, channel: Channel,
        identityReference: String? = nil,
        entitlementOverrides: [String: Any] = [:],
        increaseMemoryLimit: Bool = false,
        workspaceDirectory: URL,
        deviceUDID: String? = nil,
        edits: PackageEditOptions? = nil,
        injections: [URL] = [],
        injectionOptions: InjectionOptions = InjectionOptions(),
        appGroups: Set<String>? = nil,
        expectedChecksum: String? = nil,
        expectedSize: Int64? = nil,
        expectedBundleIdentifier: String? = nil,
        expectedVersion: String? = nil,
        signingPresetID: UUID? = nil,
        signingPresetName: String? = nil,
        displayNameOverride: String? = nil,
        signingBatchID: UUID? = nil,
        signingBatchItemID: UUID? = nil,
        signingPolicy: SigningPolicySnapshot? = nil,
        profileAssignments: [String: String] = [:],
        expectedSourceSHA256: String? = nil
    ) {
        self.source = source
        self.channel = channel
        self.identityReference = identityReference
        self.entitlementOverrides = EntitlementOverrides(entitlementOverrides)
        self.increaseMemoryLimit = increaseMemoryLimit
        self.workspaceDirectory = workspaceDirectory
        self.deviceUDID = deviceUDID
        self.edits = edits
        self.injections = injections
        self.injectionOptions = injectionOptions
        self.appGroups = appGroups
        self.expectedChecksum = expectedChecksum
        self.expectedSize = expectedSize
        self.expectedBundleIdentifier = expectedBundleIdentifier
        self.expectedVersion = expectedVersion
        self.signingPresetID = signingPresetID
        self.signingPresetName = signingPresetName
        self.displayNameOverride = displayNameOverride.map {
            URL(fileURLWithPath: $0).lastPathComponent
        }
        self.signingBatchID = signingBatchID
        self.signingBatchItemID = signingBatchItemID
        self.signingPolicy = signingPolicy
        self.profileAssignments = profileAssignments
        self.expectedSourceSHA256 = expectedSourceSHA256?.lowercased()
    }

    /// The package's display name: the source URL's last path component,
    /// for example `app.ipa` for a remote link or `x.tipa` for a file.
    public var displayName: String {
        if let displayNameOverride { return displayNameOverride }
        switch source {
        case .remote(let url), .local(let url):
            return url.lastPathComponent
        }
    }
}

/// A channel-specific receipt. Neither case means the device installed an app:
/// an OTA receipt means iOS accepted the handoff URL, and an export receipt
/// means KagiStore placed a signed artifact in its Files-visible export folder.
public enum InstallDeliveryResult: Sendable, Equatable {
    /// The copied export and its SHA-256 identity.
    case exported(URL, sha256: String)
    /// iOS accepted the OTA handoff URL for these exact signed bytes.
    case otaHandoffOpened(URL, sha256: String)
    /// OTA was unavailable, so the exact signed bytes were verified and exported instead.
    case otaFallbackExported(URL, sha256: String, reason: String)
    /// InstallationProxy accepted and completed installation on this device.
    case deviceInstalled(deviceUDID: String, sha256: String)

    public var artifactSHA256: String {
        switch self {
        case .exported(_, let sha256), .otaHandoffOpened(_, let sha256),
            .otaFallbackExported(_, let sha256, _),
            .deviceInstalled(_, let sha256):
            sha256
        }
    }
}

/// The stages every install walks through, in order.
public enum InstallStage: String, Codable, Sendable, CaseIterable {
    case validating
    case downloading
    case inspecting
    case signing
    case packaging
    case delivering
    case finished

    public var displayName: String {
        switch self {
        case .validating: return "Validating"
        case .downloading: return "Downloading"
        case .inspecting: return "Inspecting"
        case .signing: return "Signing"
        case .packaging: return "Packaging"
        case .delivering: return "Delivering"
        case .finished: return "Done"
        }
    }
}

/// Progress reported while an install runs.
public struct InstallProgress: Equatable, Sendable {
    public let stage: InstallStage
    /// Overall completion in `0...1`, derived from stage weights.
    public let fraction: Double
    /// Stage-specific detail, for example "3 of 12 files".
    public let detail: String?
    /// Bytes received so far, for download stages.
    public let bytesReceived: Int64?
    public let bytesExpected: Int64?

    public init(
        stage: InstallStage, fraction: Double, detail: String? = nil,
        bytesReceived: Int64? = nil, bytesExpected: Int64? = nil
    ) {
        self.stage = stage
        self.fraction = min(max(fraction, 0), 1)
        self.detail = detail
        self.bytesReceived = bytesReceived
        self.bytesExpected = bytesExpected
    }

    /// Stage weights that make overall progress feel linear.
    public static func fraction(for stage: InstallStage, stageProgress: Double = 0) -> Double {
        let weights: [(InstallStage, Double)] = [
            (.validating, 0.05),
            (.downloading, 0.35),
            (.inspecting, 0.10),
            (.signing, 0.30),
            (.packaging, 0.10),
            (.delivering, 0.08),
            (.finished, 0.02),
        ]
        var base = 0.0
        for (candidate, weight) in weights {
            if candidate == stage {
                return base + weight * min(max(stageProgress, 0), 1)
            }
            base += weight
        }
        return base
    }
}

/// Manual retry guidance for an install failure. This never starts a retry;
/// it tells the UI whether to offer one, require a user correction first, or
/// advise checking the previous outcome before any duplicate submission.
public enum InstallRetryDisposition: Sendable, Equatable {
    case manualRetry
    case afterCorrection
    case verifyBeforeRetry
}

/// Transport-neutral, non-persisted diagnostics for one install attempt.
/// The queue may expose this to the UI, but the job journal intentionally
/// stores no raw error text, URLs, credentials, or protocol payloads.
public struct InstallDiagnostic: Sendable, Equatable {
    public let stage: InstallStage
    public let summary: String
    public let recovery: String
    public let retryDisposition: InstallRetryDisposition

    public init(
        stage: InstallStage, summary: String, recovery: String,
        retryDisposition: InstallRetryDisposition
    ) {
        self.stage = stage
        self.summary = summary
        self.recovery = recovery
        self.retryDisposition = retryDisposition
    }
}

/// Everything that can go wrong in an install, with user-facing guidance
/// available through `StoreError`'s recovery suggestions.
public enum InstallFailure: Error, Equatable {
    /// The package failed validation before anything was touched.
    case invalidPackage(String)
    /// The download could not complete.
    case downloadFailed(String)
    /// The chosen identity is missing or unusable.
    case identityUnavailable(String)
    /// The provisioning profile cannot sign this app.
    case profileRejected(String)
    /// Signing threw; the detail names the image that failed.
    case signingFailed(String)
    /// Delivery to the device failed.
    case deliveryFailed(String)
    /// The requested channel needs something the device lacks.
    case channelUnavailable(String)
    /// The user cancelled.
    case cancelled

    /// Maps onto `StoreError` for uniform recovery text.
    public var asStoreError: StoreError {
        switch self {
        case .invalidPackage(let detail):
            return .archiveInvalid(detail)
        case .downloadFailed(let detail):
            return .networkUnavailable(detail)
        case .identityUnavailable:
            return .noSigningIdentity
        case .profileRejected(let detail):
            return .profileUnavailable(detail)
        case .signingFailed(let detail):
            return .signingFailed(detail)
        case .deliveryFailed(let detail):
            return .preconditionFailed(detail)
        case .channelUnavailable(let detail):
            return .preconditionFailed(detail)
        case .cancelled:
            return .cancelled
        }
    }

    public func diagnostic(at stage: InstallStage) -> InstallDiagnostic {
        let summary = errorDescription ?? "The install could not be completed."
        switch self {
        case .invalidPackage:
            return InstallDiagnostic(
                stage: stage, summary: summary,
                recovery: "Choose a valid IPA or TIPA package, then submit it again.",
                retryDisposition: .afterCorrection)
        case .downloadFailed:
            return InstallDiagnostic(
                stage: stage, summary: summary,
                recovery: "Check the network and package source. Retry manually after confirming the source is available.",
                retryDisposition: .manualRetry)
        case .identityUnavailable:
            return InstallDiagnostic(
                stage: stage, summary: summary,
                recovery: "Import or select a usable signing identity, then submit the request again.",
                retryDisposition: .afterCorrection)
        case .profileRejected:
            return InstallDiagnostic(
                stage: stage, summary: summary,
                recovery: "Select or renew a provisioning profile that authorizes this app, certificate, and target device.",
                retryDisposition: .afterCorrection)
        case .signingFailed:
            return InstallDiagnostic(
                stage: stage, summary: summary,
                recovery: "Review the signing details and package options before creating a new attempt.",
                retryDisposition: .afterCorrection)
        case .deliveryFailed:
            return InstallDiagnostic(
                stage: stage, summary: summary,
                recovery: "Check the selected delivery route and its prerequisites. Verify the device or output before submitting a duplicate attempt.",
                retryDisposition: .manualRetry)
        case .channelUnavailable:
            return InstallDiagnostic(
                stage: stage, summary: summary,
                recovery: "Choose an available OTA handoff or IPA export route. The unavailable route did not authorize a device operation.",
                retryDisposition: .afterCorrection)
        case .cancelled:
            return InstallDiagnostic(
                stage: stage, summary: summary,
                recovery: "Start a new attempt when ready.",
                retryDisposition: .manualRetry)
        }
    }
}

extension InstallFailure: LocalizedError {
    public var errorDescription: String? { asStoreError.errorDescription }
    public var recoverySuggestion: String? { asStoreError.recoverySuggestion }
}
