//
//  SigningResult.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// What a signing run produced.
public struct SigningResult: Equatable, Sendable {
    public let outputURL: URL
    /// Bundle identifier of the signed app.
    public let bundleIdentifier: String
    /// How many Mach-O images were signed.
    public let signedImageCount: Int
    /// UUID of the embedded provisioning profile.
    public let profileUUID: String
    /// Duration of the run.
    public let duration: TimeInterval
    /// Non-fatal observations the signer attached (expiring inputs,
    /// wildcard profiles, dropped entitlements, capability-based selection).
    public let warnings: [String]
    /// Additional public metadata used by results/history; never credentials.
    public let displayName: String?
    public let version: String?
    /// Backend selected by policy (e.g. Core).
    public let backendID: String?
    public let backendName: String?
    /// Concrete implementation that executed (e.g. Native inside Core).
    public let executedBackendID: String?
    public let executedBackendName: String?
    public let certificateFingerprint: String?
    public let certificateName: String?
    public let presetID: UUID?
    public let presetName: String?
    /// Explicit channel receipt; it is not a device-install confirmation.
    public let deliveryResult: InstallDeliveryResult?

    public init(
        outputURL: URL, bundleIdentifier: String,
        signedImageCount: Int, profileUUID: String,
        duration: TimeInterval,
        warnings: [String] = [],
        displayName: String? = nil, version: String? = nil,
        backendID: String? = nil, backendName: String? = nil,
        executedBackendID: String? = nil, executedBackendName: String? = nil,
        certificateFingerprint: String? = nil, certificateName: String? = nil,
        presetID: UUID? = nil, presetName: String? = nil,
        deliveryResult: InstallDeliveryResult? = nil
    ) {
        self.outputURL = outputURL
        self.bundleIdentifier = bundleIdentifier
        self.signedImageCount = signedImageCount
        self.profileUUID = profileUUID
        self.duration = duration
        self.warnings = warnings
        self.displayName = displayName
        self.version = version
        self.backendID = backendID
        self.backendName = backendName
        self.executedBackendID = executedBackendID
        self.executedBackendName = executedBackendName
        self.certificateFingerprint = certificateFingerprint
        self.certificateName = certificateName
        self.presetID = presetID
        self.presetName = presetName
        self.deliveryResult = deliveryResult
    }

    func withMetadata(
        displayName: String?, version: String?, backendID: String?,
        backendName: String?, certificateFingerprint: String?,
        certificateName: String?, presetID: UUID?, presetName: String?,
        warnings: [String]? = nil,
        executedBackendID: String? = nil,
        executedBackendName: String? = nil
    ) -> SigningResult {
        SigningResult(
            outputURL: outputURL,
            bundleIdentifier: bundleIdentifier,
            signedImageCount: signedImageCount,
            profileUUID: profileUUID,
            duration: duration,
            warnings: warnings ?? self.warnings,
            displayName: displayName ?? self.displayName,
            version: version ?? self.version,
            backendID: backendID ?? self.backendID,
            backendName: backendName ?? self.backendName,
            executedBackendID: executedBackendID ?? self.executedBackendID,
            executedBackendName: executedBackendName ?? self.executedBackendName,
            certificateFingerprint: certificateFingerprint ?? self.certificateFingerprint,
            certificateName: certificateName ?? self.certificateName,
            presetID: presetID ?? self.presetID,
            presetName: presetName ?? self.presetName,
            deliveryResult: self.deliveryResult)
    }

    func withExecutionBackend(id: String, name: String) -> SigningResult {
        SigningResult(
            outputURL: outputURL,
            bundleIdentifier: bundleIdentifier,
            signedImageCount: signedImageCount,
            profileUUID: profileUUID,
            duration: duration,
            warnings: warnings,
            displayName: displayName,
            version: version,
            backendID: backendID,
            backendName: backendName,
            executedBackendID: id,
            executedBackendName: name,
            certificateFingerprint: certificateFingerprint,
            certificateName: certificateName,
            presetID: presetID,
            presetName: presetName,
            deliveryResult: deliveryResult)
    }

    func withDeliveryResult(_ result: InstallDeliveryResult?) -> SigningResult {
        SigningResult(
            outputURL: outputURL,
            bundleIdentifier: bundleIdentifier,
            signedImageCount: signedImageCount,
            profileUUID: profileUUID,
            duration: duration,
            warnings: warnings,
            displayName: displayName,
            version: version,
            backendID: backendID,
            backendName: backendName,
            executedBackendID: executedBackendID,
            executedBackendName: executedBackendName,
            certificateFingerprint: certificateFingerprint,
            certificateName: certificateName,
            presetID: presetID,
            presetName: presetName,
            deliveryResult: result)
    }
}
