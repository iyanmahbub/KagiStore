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
        let buildNumber: String?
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

    struct MainExecutableAuditResult {
        let isEncrypted: Bool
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
            buildNumber: mainBundle.metadata.buildNumber,
            isFairPlayEncrypted: mainBundle.encrypted,
            issues: issues,
            udidMatch: provisioning.match,
            architectures: mainBundle.architectures,
            auditedExtensionCount: extensionAudit.count
        )
    }

    /// Compares dotted versions and common numeric revision suffixes (for example `1.2-2`).
    public static func compareVersions(_ lhs: String, isLessThan rhs: String) -> Bool {
        let left = versionParts(lhs)
        let right = versionParts(rhs)
        for index in 0..<max(left.core.count, right.core.count) {
            let leftValue = index < left.core.count ? left.core[index] : 0
            let rightValue = index < right.core.count ? right.core[index] : 0
            if leftValue != rightValue { return leftValue < rightValue }
        }
        if left.suffix == right.suffix { return false }
        guard let leftSuffix = left.suffix else {
            return right.suffix?.contains(where: \.isText) == false
        }
        guard let rightSuffix = right.suffix else {
            return leftSuffix.contains(where: \.isText)
        }
        for index in 0..<max(leftSuffix.count, rightSuffix.count) {
            guard index < leftSuffix.count else { return true }
            guard index < rightSuffix.count else { return false }
            if leftSuffix[index] != rightSuffix[index] {
                return leftSuffix[index] < rightSuffix[index]
            }
        }
        return false
    }

    private enum VersionPart: Comparable {
        case number(Int)
        case text(String)

        var isText: Bool {
            if case .text = self { true } else { false }
        }

        static func < (lhs: Self, rhs: Self) -> Bool {
            switch (lhs, rhs) {
            case let (.number(left), .number(right)): return left < right
            case (.number, .text): return true
            case (.text, .number): return false
            case let (.text(left), .text(right)): return left < right
            }
        }
    }

    private static func versionParts(_ rawValue: String) -> (core: [Int], suffix: [VersionPart]?) {
        var value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if value.hasPrefix("v") { value.removeFirst() }
        let sections = value.split(maxSplits: 1, whereSeparator: { $0 == "-" || $0 == "+" })
        let coreText = sections.first.map(String.init) ?? ""
        let numericCore = String(coreText.prefix { $0.isNumber || $0 == "." })
        let core = numericCore.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        guard sections.count > 1 else { return (core, nil) }
        let tail = sections[1]
        var tokens: [VersionPart] = []
        var token = ""
        var isNumeric: Bool?
        for character in tail {
            guard character.isLetter || character.isNumber else {
                if let isNumeric, !token.isEmpty {
                    appendVersionToken(token, numeric: isNumeric, to: &tokens)
                }
                token = ""
                isNumeric = nil
                continue
            }
            let numeric = character.isNumber
            if let current = isNumeric, current != numeric, !token.isEmpty {
                appendVersionToken(token, numeric: current, to: &tokens)
                token = ""
            }
            token.append(character)
            isNumeric = numeric
        }
        if let isNumeric, !token.isEmpty {
            appendVersionToken(token, numeric: isNumeric, to: &tokens)
        }
        return (core, tokens)
    }

    private static func appendVersionToken(
        _ token: String,
        numeric: Bool,
        to parts: inout [VersionPart]
    ) {
        if numeric, let number = Int(token) {
            parts.append(.number(number))
        } else {
            parts.append(.text(token))
        }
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
