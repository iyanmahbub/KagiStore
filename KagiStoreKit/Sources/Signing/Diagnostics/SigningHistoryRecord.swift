//
//  SigningHistoryRecord.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Secret-free metadata for one signing attempt. Paths, private keys,
/// passwords, P12 bytes, and profile contents are deliberately excluded.
public struct SigningHistoryRecord: Codable, Hashable, Sendable, Identifiable {
    public enum VerificationStatus: String, Codable, Sendable {
        case verified
        case failed
        case notCompleted
    }

    public enum StagedArtifactRecoveryStatus: String, Codable, Sendable {
        case notApplicable
        case retainedForRecovery
        case unknown
    }

    public struct BundleProfileAssignment: Codable, Hashable, Sendable, Identifiable {
        public let bundleIdentifier: String
        public let profileUUID: String
        public var id: String { "\(bundleIdentifier):\(profileUUID)" }

        public init(bundleIdentifier: String, profileUUID: String) {
            self.bundleIdentifier = Self.restrictedIdentifier(bundleIdentifier, limit: 255)
            self.profileUUID = Self.restrictedIdentifier(profileUUID, limit: 80)
        }

        public var isValid: Bool {
            !bundleIdentifier.isEmpty && !profileUUID.isEmpty
                && Self.restrictedIdentifier(bundleIdentifier, limit: 255) == bundleIdentifier
                && Self.restrictedIdentifier(profileUUID, limit: 80) == profileUUID
        }

        private static func restrictedIdentifier(_ value: String, limit: Int) -> String {
            let candidate = String(value.prefix(limit))
            guard
                candidate.range(
                    of: "^[A-Za-z0-9._-]+$", options: .regularExpression) != nil
            else { return "" }
            return candidate
        }
    }

    public enum Outcome: String, Codable, Sendable {
        case succeeded
        case failed
        case cancelled
    }

    /// Delivery lifecycle remains separate from signature outcome. The
    /// device-confirmed case is reserved for a future authoritative adapter.
    public enum DeliveryStatus: String, Codable, Sendable {
        case notStarted
        case signedArtifact
        case exported
        case otaHandoffAccepted
        case failed
        case cancelled
        case interrupted
        case deviceInstallRequested
        case deviceInstallConfirmed

        public var displayName: String {
            switch self {
            case .notStarted: "Not started"
            case .signedArtifact: "Signed artifact"
            case .exported: "Exported IPA"
            case .otaHandoffAccepted: "OTA handoff accepted"
            case .failed: "Delivery failed"
            case .cancelled: "Cancelled"
            case .interrupted: "Interrupted"
            case .deviceInstallRequested: "Device install requested"
            case .deviceInstallConfirmed: "Device installation confirmed"
            }
        }
    }

    public let id: UUID
    public let signedAt: Date
    public let packageName: String
    public let displayName: String?
    public let outcome: Outcome
    /// Policy-selected backend and concrete backend, stored separately for composites.
    public let backendID: String?
    public let backendName: String?
    public let executedBackendID: String?
    public let executedBackendName: String?
    /// Non-fatal backend warning summary, sanitized for persistence.
    public let backendNote: String?
    /// SHA-256 of the public leaf certificate DER, never its private key.
    public let certificateFingerprint: String?
    public let certificateName: String?
    public let profileUUID: String?
    public let profileAssignments: [BundleProfileAssignment]?
    public let appBundleInventory: [String]?
    public let signedImageCount: Int?
    public let inputPackageSHA256: String?
    public let requestedEntitlementKeys: [String]?
    public let codeDirectoryVerification: VerificationStatus?
    public let cmsVerification: VerificationStatus?
    public let resourceSealVerification: VerificationStatus?
    public let entitlementAuthorizationVerification: VerificationStatus?
    /// Only a categorical status is retained; temporary filesystem paths are never persisted.
    public let stagedArtifactRecovery: StagedArtifactRecoveryStatus?
    public let bundleIdentifier: String?
    public let version: String?
    /// Canonical feed/app/version/link attribution; never the signed retrieval URL.
    public let sourceProvenance: LibraryEntry.SourceProvenance?
    public let failureStage: String?
    public let failureReason: String?
    public let recoverySuggestion: String?
    /// Channel and typed handoff state; never contains a URL, token, or path.
    public let deliveryChannel: String?
    public let deliveryStatus: DeliveryStatus?
    /// SHA-256 identifies the signed artifact without persisting its path.
    public let deliveryArtifactSHA256: String?
    public let presetID: UUID?
    public let presetName: String?
    public let batchID: UUID?
    public let batchItemID: UUID?

    public init(
        id: UUID = UUID(), signedAt: Date = Date(), packageName: String,
        displayName: String? = nil, outcome: Outcome,
        backendID: String? = nil, backendName: String? = nil,
        executedBackendID: String? = nil, executedBackendName: String? = nil,
        backendNote: String? = nil,
        certificateFingerprint: String? = nil, certificateName: String? = nil,
        profileUUID: String? = nil,
        profileAssignments: [BundleProfileAssignment]? = nil,
        appBundleInventory: [String]? = nil,
        signedImageCount: Int? = nil,
        inputPackageSHA256: String? = nil,
        requestedEntitlementKeys: [String]? = nil,
        codeDirectoryVerification: VerificationStatus? = nil,
        cmsVerification: VerificationStatus? = nil,
        resourceSealVerification: VerificationStatus? = nil,
        entitlementAuthorizationVerification: VerificationStatus? = nil,
        stagedArtifactRecovery: StagedArtifactRecoveryStatus? = nil,
        bundleIdentifier: String? = nil,
        version: String? = nil,
        sourceProvenance: LibraryEntry.SourceProvenance? = nil,
        failureStage: String? = nil,
        failureReason: String? = nil,
        recoverySuggestion: String? = nil,
        deliveryChannel: String? = nil,
        deliveryStatus: DeliveryStatus? = nil,
        deliveryArtifactSHA256: String? = nil,
        presetID: UUID? = nil, presetName: String? = nil, batchID: UUID? = nil,
        batchItemID: UUID? = nil
    ) {
        self.id = id
        self.signedAt = signedAt
        self.packageName = Self.safeFilename(packageName)
        self.displayName = Self.safePublicLabel(displayName, limit: 160)
        self.outcome = outcome
        self.backendID = Self.safeText(backendID, limit: 40)
        self.backendName = Self.safeText(backendName, limit: 80)
        self.executedBackendID = Self.safeText(executedBackendID, limit: 40)
        self.executedBackendName = Self.safeText(executedBackendName, limit: 80)
        self.backendNote = Self.safeDiagnostic(backendNote)
        self.certificateFingerprint = Self.safeFingerprint(certificateFingerprint)
        self.certificateName = Self.safePublicLabel(certificateName, limit: 160)
        self.profileUUID = Self.safeText(profileUUID, limit: 80)
        self.profileAssignments = profileAssignments.map {
            Array(
                Set($0.filter(\.isValid)).sorted {
                    $0.bundleIdentifier == $1.bundleIdentifier
                        ? $0.profileUUID < $1.profileUUID
                        : $0.bundleIdentifier < $1.bundleIdentifier
                }.prefix(64))
        }
        self.appBundleInventory = appBundleInventory.map {
            Array(Set($0.compactMap(Self.safeBundleIdentifier)).sorted().prefix(64))
        }
        self.signedImageCount = signedImageCount.flatMap { $0 >= 0 ? $0 : nil }
        self.inputPackageSHA256 = Self.safeFingerprint(inputPackageSHA256)
        self.requestedEntitlementKeys = requestedEntitlementKeys.map {
            Array(Set($0.compactMap(Self.safeEntitlementKey)).sorted().prefix(128))
        }
        self.codeDirectoryVerification = codeDirectoryVerification
        self.cmsVerification = cmsVerification
        self.resourceSealVerification = resourceSealVerification
        self.entitlementAuthorizationVerification = entitlementAuthorizationVerification
        self.stagedArtifactRecovery = stagedArtifactRecovery
        self.bundleIdentifier = bundleIdentifier.flatMap(Self.safeBundleIdentifier)
        self.version = Self.safeText(version, limit: 80)
        self.sourceProvenance = sourceProvenance
        self.failureStage = Self.safeText(failureStage, limit: 60)
        self.failureReason = Self.safeDiagnostic(failureReason)
        self.recoverySuggestion = Self.safeDiagnostic(recoverySuggestion)
        let allowedChannels = Set(["export", "ota", "tunnel"])
        self.deliveryChannel = deliveryChannel.flatMap {
            allowedChannels.contains($0) ? $0 : nil
        }
        self.deliveryStatus = deliveryStatus
        self.deliveryArtifactSHA256 = Self.safeFingerprint(deliveryArtifactSHA256)
        self.presetID = presetID
        self.presetName = Self.safePublicLabel(presetName, limit: 80)
        self.batchID = batchID
        self.batchItemID = batchItemID
    }

    public var isValid: Bool {
        let identityFieldsAreSafe =
            packageName == Self.safeFilename(packageName)
            && signedAt.timeIntervalSince1970.isFinite
            && Self.isSafePublicLabel(displayName, limit: 160)
            && Self.isSafe(backendID, limit: 40)
            && Self.isSafe(backendName, limit: 80)
            && Self.isSafe(executedBackendID, limit: 40)
            && Self.isSafe(executedBackendName, limit: 80)
            && Self.isSafe(backendNote, limit: 500, diagnostic: true)
            && Self.isSafePublicLabel(certificateName, limit: 160)
            && Self.isSafe(profileUUID, limit: 80)
            && Self.isSafe(version, limit: 80)
            && Self.isSafe(failureStage, limit: 60)
            && Self.isSafe(failureReason, limit: 500, diagnostic: true)
            && Self.isSafe(recoverySuggestion, limit: 500, diagnostic: true)
            && Self.isSafePublicLabel(presetName, limit: 80)
        let optionalEvidenceIsSafe =
            profileAssignments.map {
                $0.count <= 64 && $0.allSatisfy(\.isValid)
            } != false
            && appBundleInventory.map {
                $0.count <= 64 && $0.allSatisfy { Self.safeBundleIdentifier($0) == $0 }
            } != false
            && signedImageCount.map { $0 >= 0 } != false
            && inputPackageSHA256.map { Self.safeFingerprint($0) == $0 } != false
            && requestedEntitlementKeys.map {
                $0.count <= 128 && $0.allSatisfy { Self.safeEntitlementKey($0) == $0 }
            } != false
            && bundleIdentifier.map { Self.safeBundleIdentifier($0) == $0 } != false
            && certificateFingerprint.map { Self.safeFingerprint($0) == $0 } != false
        let verificationStateIsConsistent =
            Self.isVerificationStatusConsistent(
                codeDirectoryVerification, outcome: outcome)
            && Self.isVerificationStatusConsistent(cmsVerification, outcome: outcome)
            && Self.isVerificationStatusConsistent(resourceSealVerification, outcome: outcome)
            && Self.isVerificationStatusConsistent(
                entitlementAuthorizationVerification, outcome: outcome)
        let deliveryStateIsConsistent =
            deliveryChannel.map {
                ["export", "ota", "tunnel"].contains($0)
            } != false
            && deliveryArtifactSHA256.map { Self.safeFingerprint($0) == $0 } != false
            && Self.deliveryMetadataIsConsistent(
                channel: deliveryChannel,
                status: deliveryStatus,
                digest: deliveryArtifactSHA256)
        return identityFieldsAreSafe && optionalEvidenceIsSafe
            && verificationStateIsConsistent && deliveryStateIsConsistent
    }

    private static func isVerificationStatusConsistent(
        _ status: VerificationStatus?, outcome: Outcome
    ) -> Bool {
        guard let status else { return true }
        switch status {
        case .verified: return outcome == .succeeded
        case .failed: return outcome != .succeeded
        case .notCompleted: return true
        }
    }

    private static func deliveryMetadataIsConsistent(
        channel: String?, status: DeliveryStatus?, digest: String?
    ) -> Bool {
        guard let status else { return digest == nil }
        switch status {
        case .exported:
            return channel == "export" && digest != nil
        case .otaHandoffAccepted:
            return channel == "ota" && digest != nil
        case .deviceInstallRequested, .deviceInstallConfirmed:
            return channel == "tunnel" && digest != nil
        case .notStarted, .signedArtifact, .failed, .cancelled, .interrupted:
            return true
        }
    }

    private static func safeFilename(_ value: String) -> String {
        let normalized = value.replacingOccurrences(of: "\\", with: "/")
        let basename = normalized.split(separator: "/").last.map(String.init) ?? ""
        guard !basename.isEmpty, basename != ".", basename != ".." else {
            return "package.ipa"
        }
        return safePublicLabel(basename, limit: 200) ?? "package.ipa"
    }

    private static func safeDiagnostic(_ value: String?) -> String? {
        guard var text = safeText(value, limit: 500) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        if let urls = try? NSRegularExpression(
            pattern: "(?i)\\bhttps?://[^\\s\\\"'<>]+")
        {
            text = urls.stringByReplacingMatches(
                in: text, range: range, withTemplate: "[redacted URL]")
        }
        let secretRange = NSRange(text.startIndex..<text.endIndex, in: text)
        if let secrets = try? NSRegularExpression(
            pattern: "(?i)(password|passphrase|token|authorization|secret|cookie|p12|privatekey)(\\s*[:=]\\s*)[^\\s,;]+")
        {
            text = secrets.stringByReplacingMatches(
                in: text, range: secretRange, withTemplate: "$1=[redacted]")
        }
        let pathRange = NSRange(text.startIndex..<text.endIndex, in: text)
        if let paths = try? NSRegularExpression(
            pattern: "(?i)(/Users/|/private/|/var/|/tmp/)[^\\s,;]+")
        {
            text = paths.stringByReplacingMatches(
                in: text, range: pathRange, withTemplate: "[redacted path]")
        }
        return text
    }

    private static func safeEntitlementKey(_ value: String) -> String? {
        guard let key = safeText(value, limit: 255),
            key.range(of: "^[A-Za-z0-9._-]+$", options: .regularExpression) != nil
        else { return "[redacted sensitive entitlement key]" }
        let lowercased = key.lowercased()
        if ["password", "token", "secret", "private", "credential", "cookie"].contains(where: { lowercased.contains($0) }) {
            return "[redacted sensitive entitlement key]"
        }
        return key
    }

    private static func safeBundleIdentifier(_ value: String) -> String? {
        guard value.count <= 255,
            value.range(of: "^[A-Za-z0-9._-]+$", options: .regularExpression) != nil
        else { return nil }
        return value
    }

    private static func safeFingerprint(_ value: String?) -> String? {
        guard let value else { return nil }
        let normalized = value.lowercased()
        guard normalized.count == 64,
            normalized.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
        else { return nil }
        return normalized
    }

    private static func isSafe(
        _ value: String?, limit: Int, diagnostic: Bool = false
    ) -> Bool {
        guard let value else { return true }
        let sanitized =
            diagnostic
            ? safeDiagnostic(value)
            : safeText(value, limit: limit)
        return sanitized == value
    }

    private static func safePublicLabel(_ value: String?, limit: Int) -> String? {
        guard let text = safeText(value, limit: limit) else { return nil }
        return safeDiagnostic(text).map { String($0.prefix(limit)) }
    }

    private static func isSafePublicLabel(_ value: String?, limit: Int) -> Bool {
        guard let value else { return true }
        return safePublicLabel(value, limit: limit) == value
    }

    private static func safeText(_ value: String?, limit: Int) -> String? {
        guard let value else { return nil }
        let visible = String(
            value.unicodeScalars.filter {
                !CharacterSet.controlCharacters.contains($0)
            }.prefix(limit)
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        return visible.isEmpty ? nil : visible
    }
}
