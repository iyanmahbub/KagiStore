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
        expectedSize: Int64? = nil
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
    }

    /// The package's display name: the source URL's last path component,
    /// for example `app.ipa` for a remote link or `x.tipa` for a file.
    public var displayName: String {
        switch source {
        case .remote(let url), .local(let url):
            return url.lastPathComponent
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
}

extension InstallFailure: LocalizedError {
    public var errorDescription: String? { asStoreError.errorDescription }
    public var recoverySuggestion: String? { asStoreError.recoverySuggestion }
}
