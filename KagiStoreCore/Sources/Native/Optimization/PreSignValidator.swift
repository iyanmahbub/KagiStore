// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreMachO
import Storage

/// Pre-sign compatibility, FairPlay DRM, UDID inclusion, and certificate health validator.
public struct PreSignValidator: Sendable {
    struct BundleMetadata {
        let bundleIdentifier: String
        let hasValidBundleIdentifier: Bool
        let displayName: String
        let version: String
        let minimumOSVersion: String?
        let hasMinimumOSOverride: Bool
        let executableName: String?
    }

    struct MainBundleAuditResult {
        let metadata: BundleMetadata
        let encrypted: Bool
        let architectures: [String]
        let issues: [PreSignIssue]
    }

    struct MainProvisioningAuditResult {
        let match: UDIDMatchResult?
        let issues: [PreSignIssue]
    }

    let udidMatcher: UDIDMatcher

    public init(udidMatcher: UDIDMatcher = UDIDMatcher()) {
        self.udidMatcher = udidMatcher
    }

    /// Validates an unpacked `.app` bundle against the host OS version, FairPlay DRM state,
    /// provisioning UDID list, and certificate status.
    // swiftlint:disable:next function_parameter_count
    public func validate(
        appBundleURL: URL,
        hostOSVersion: String,
        deviceUDID: String? = nil,
        mobileProvisionData: Data? = nil,
        certificateExpirationDate: Date? = nil,
        revocationStatus: RevocationStatus? = nil,
        customEntitlementsXML: String? = nil,
        selectedAppGroups: [String]? = nil,
        minimumOSVersionOverride: String? = nil,
        extensionProfileData: [String: Data] = [:],
        strippedExtensionIdentifiers: [String] = [],
        removeUncoveredExtensions: Bool = false,
        originalBundleIdentifier: String? = nil,
        effectiveBundleIdentifier: String? = nil,
        signingCertificateDER: Data? = nil,
        evaluationDate: Date = .now
    ) throws -> PreSignValidationReport {
        let mainBundle = try auditMainBundle(
            at: appBundleURL,
            hostOSVersion: hostOSVersion,
            minimumOSVersionOverride: minimumOSVersionOverride
        )
        let provisioning = try auditMainProvisioning(
            data: mobileProvisionData,
            bundleIdentifier: mainBundle.metadata.bundleIdentifier,
            deviceUDID: deviceUDID,
            customEntitlementsXML: customEntitlementsXML,
            selectedAppGroups: selectedAppGroups,
            signingCertificateDER: signingCertificateDER,
            evaluationDate: evaluationDate
        )
        let extensionAudit = auditExtensions(
            in: appBundleURL,
            configuration: PreSignExtensionAuditConfiguration(
                hostOSVersion: hostOSVersion,
                deviceUDID: deviceUDID,
                mainProvisionData: mobileProvisionData,
                extensionProfileData: extensionProfileData,
                strippedExtensionIdentifiers: strippedExtensionIdentifiers,
                removeUncoveredExtensions: removeUncoveredExtensions,
                originalBundleIdentifier: originalBundleIdentifier,
                effectiveBundleIdentifier: effectiveBundleIdentifier,
                minimumOSVersionOverride: minimumOSVersionOverride,
                signingCertificateDER: signingCertificateDER,
                evaluationDate: evaluationDate
            )
        )
        var issues = mainBundle.issues
        issues.append(contentsOf: provisioning.issues)
        issues.append(contentsOf: extensionAudit.issues)
        issues.append(contentsOf: certificateIssues(
            expirationDate: certificateExpirationDate,
            revocationStatus: revocationStatus,
            evaluationDate: evaluationDate
        ))
        return PreSignValidationReport(
            bundleIdentifier: mainBundle.metadata.bundleIdentifier,
            displayName: mainBundle.metadata.displayName,
            version: mainBundle.metadata.version,
            minimumOSVersion: mainBundle.metadata.minimumOSVersion,
            isFairPlayEncrypted: mainBundle.encrypted,
            issues: issues,
            udidMatch: provisioning.match,
            architectures: mainBundle.architectures,
            auditedExtensionCount: extensionAudit.count
        )
    }

    /// Compares dotted numeric OS versions (e.g. `"17.2"` < `"18.0"`).
    public static func compareVersions(_ lhs: String, isLessThan rhs: String) -> Bool {
        let leftParts = lhs.split(separator: ".").map { Int($0.prefix(while: \.isNumber)) ?? 0 }
        let rightParts = rhs.split(separator: ".").map { Int($0.prefix(while: \.isNumber)) ?? 0 }
        let count = max(leftParts.count, rightParts.count)
        for idx in 0..<count {
            let lVal = idx < leftParts.count ? leftParts[idx] : 0
            let rVal = idx < rightParts.count ? rightParts[idx] : 0
            if lVal != rVal {
                return lVal < rVal
            }
        }
        return false
    }

}

extension String {
    /// Returns a trimmed dotted-numeric version, or nil when the value is empty or malformed.
    var nilIfEmptyAndNumeric: String? {
        guard !isEmpty,
              split(separator: ".", omittingEmptySubsequences: false).allSatisfy({
                  !$0.isEmpty && $0.allSatisfy(\.isNumber)
              }) else {
            return nil
        }
        return self
    }
}
