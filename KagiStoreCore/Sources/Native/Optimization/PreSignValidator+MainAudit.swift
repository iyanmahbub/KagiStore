// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreMachO
import Storage

extension PreSignValidator {
    private func bundleMetadata(
        at appBundleURL: URL,
        minimumOSVersionOverride: String?
    ) throws -> BundleMetadata {
        let infoURL = appBundleURL.appendingPathComponent("Info.plist")
        guard let infoData = try? Data(contentsOf: infoURL),
              let info = try? PropertyListSerialization.propertyList(
                from: infoData,
                format: nil
              ) as? [String: Any] else {
            throw KagiError.invalidInput("Application bundle does not contain a readable Info.plist.")
        }

        let rawBundleIdentifier = info["CFBundleIdentifier"] as? String
        let bundleIdentifier = rawBundleIdentifier ?? "unknown.bundle"
        let displayName = (info["CFBundleDisplayName"] as? String)
            ?? (info["CFBundleName"] as? String)
            ?? appBundleURL.deletingPathExtension().lastPathComponent
        let version = (info["CFBundleShortVersionString"] as? String)
            ?? (info["CFBundleVersion"] as? String)
            ?? "1.0"
        let overriddenMinimum = minimumOSVersionOverride?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nilIfEmptyAndNumeric
        return BundleMetadata(
            bundleIdentifier: bundleIdentifier,
            hasValidBundleIdentifier: rawBundleIdentifier.map(Self.isValidBundleIdentifier) ?? false,
            displayName: displayName,
            version: version,
            buildNumber: info["CFBundleVersion"] as? String,
            minimumOSVersion: overriddenMinimum ?? (info["MinimumOSVersion"] as? String),
            hasMinimumOSOverride: overriddenMinimum != nil,
            executableName: info["CFBundleExecutable"] as? String
        )
    }

    private func minimumOSIssues(
        _ metadata: BundleMetadata,
        hostOSVersion: String
    ) -> [PreSignIssue] {
        guard !metadata.hasMinimumOSOverride,
              let minimumOS = metadata.minimumOSVersion,
              !minimumOS.isEmpty,
              Self.compareVersions(hostOSVersion, isLessThan: minimumOS) else {
            return []
        }
        return [PreSignIssue(
            severity: .error,
            code: .minimumOSIncompatible,
            message: "\(metadata.displayName) requires iOS \(minimumOS) or newer "
                + "(current device runs iOS \(hostOSVersion))."
        )]
    }

    private func inspectMainExecutable(
        _ metadata: BundleMetadata,
        in appBundleURL: URL
    ) -> MainExecutableAuditResult {
        guard let executableName = metadata.executableName,
              !executableName.isEmpty,
              !executableName.contains("/"),
              !executableName.contains("\\"),
              !executableName.contains("\0") else {
            return MainExecutableAuditResult(
                isEncrypted: false,
                architectures: [],
                issues: [missingExecutableIssue("Application Info.plist does not declare a safe CFBundleExecutable.")]
            )
        }
        let executableURL = appBundleURL.appendingPathComponent(executableName)
        guard let executableData = try? Data(contentsOf: executableURL) else {
            return MainExecutableAuditResult(
                isEncrypted: false,
                architectures: [],
                issues: [missingExecutableIssue(
                    "Missing main executable binary '\(executableName)' inside "
                        + "\(appBundleURL.lastPathComponent)."
                )]
            )
        }

        return inspectMainExecutableData(metadata, executableData)
    }

    private func inspectMainExecutableData( // swiftlint:disable:this function_body_length
        _ metadata: BundleMetadata,
        _ executableData: Data
    ) -> MainExecutableAuditResult {
        let inspection: MachODependencyReport
        do {
            inspection = try TweakDependencyInspector().inspect(machOData: executableData)
        } catch {
            return MainExecutableAuditResult(
                isEncrypted: false,
                architectures: [],
                issues: [PreSignIssue(
                    severity: .error,
                    code: .malformedMachO,
                    message: "The main executable could not be parsed as a Mach-O binary."
                )]
            )
        }

        var issues: [PreSignIssue] = []
        if !inspection.architectures.contains("arm64") {
            issues.append(PreSignIssue(
                severity: .error,
                code: .unsupportedArchitecture,
                message: "The main executable has no arm64 slice. Found: "
                    + "\(inspection.architectures.joined(separator: ", "))."
            ))
        }

        let encrypted: Bool
        do {
            encrypted = try TweakDependencyInspector.isFairPlayEncrypted(machOData: executableData)
        } catch {
            issues.append(PreSignIssue(
                severity: .error,
                code: .malformedMachO,
                message: "The main executable encryption commands could not be parsed."
            ))
            return MainExecutableAuditResult(
                isEncrypted: false,
                architectures: inspection.architectures,
                issues: issues
            )
        }
        if encrypted {
            issues.append(PreSignIssue(
                severity: .error,
                code: .fairPlayEncrypted,
                message: "\(metadata.displayName) is encrypted with Apple FairPlay DRM and must be "
                    + "decrypted before signing."
            ))
        }
        return MainExecutableAuditResult(
            isEncrypted: encrypted,
            architectures: inspection.architectures,
            issues: issues
        )
    }

    private func missingExecutableIssue(_ message: String) -> PreSignIssue {
        PreSignIssue(severity: .error, code: .missingExecutable, message: message)
    }

    private func validateProvisioningDevice(
        _ profileData: Data,
        deviceUDID: String?,
        evaluationDate: Date
    ) throws -> (match: UDIDMatchResult, issues: [PreSignIssue]) {
        let match = try udidMatcher.evaluate(mobileProvisionData: profileData, deviceUDID: deviceUDID)
        var issues: [PreSignIssue] = []
        if let expirationDate = match.expirationDate, expirationDate <= evaluationDate {
            issues.append(PreSignIssue(
                severity: .error,
                code: .expiredProfile,
                message: "The provisioning profile expired on "
                    + "\(expirationDate.formatted(date: .abbreviated, time: .omitted))."
            ))
        }
        if let normalizedUDID = UDIDMatcher.normalizeUDID(deviceUDID),
           !normalizedUDID.isEmpty,
           !match.isDeviceIncluded {
            issues.append(PreSignIssue(
                severity: .error,
                code: .deviceUDIDMissing,
                message: "Device UDID \(normalizedUDID) is not included in the provisioning "
                    + "profile's ProvisionedDevices list."
            ))
        }
        return (match, issues)
    }

    private func entitlementIssues(
        profileData: Data,
        bundleIdentifier: String,
        customEntitlementsXML: String?,
        selectedAppGroups: [String]?
    ) -> [PreSignIssue] {
        do {
            _ = try SigningEntitlements.data(
                profileData: profileData,
                customEntitlementsXML: customEntitlementsXML,
                bundleIdentifier: bundleIdentifier,
                selectedAppGroups: selectedAppGroups
            )
            return []
        } catch let error as SigningEntitlements.ValidationError {
            let code: PreSignIssue.Code
            if case .applicationIdentifierMismatch = error {
                code = .applicationIdentifierMismatch
            } else {
                code = .unauthorizedEntitlement
            }
            return [PreSignIssue(severity: .error, code: code, message: error.localizedDescription)]
        } catch {
            return [PreSignIssue(
                severity: .error,
                code: .unauthorizedEntitlement,
                message: error.localizedDescription
            )]
        }
    }

    func certificateIssues(
        expirationDate: Date?,
        revocationStatus: RevocationStatus?,
        evaluationDate: Date
    ) -> [PreSignIssue] {
        var issues: [PreSignIssue] = []
        if let expirationDate, expirationDate <= evaluationDate {
            issues.append(PreSignIssue(
                severity: .error,
                code: .expiredCertificate,
                message: "The signing certificate expired on "
                    + "\(expirationDate.formatted(date: .abbreviated, time: .omitted))."
            ))
        }
        if case .revoked(_, let reason) = revocationStatus {
            let suffix = reason.map { " (\($0))" } ?? ""
            issues.append(PreSignIssue(
                severity: .error,
                code: .revokedCertificate,
                message: "The signing certificate has been revoked by Apple\(suffix)."
            ))
        }
        return issues
    }

    func auditMainBundle(
        at appBundleURL: URL,
        hostOSVersion: String,
        minimumOSVersionOverride: String?
    ) throws -> MainBundleAuditResult {
        let metadata = try bundleMetadata(
            at: appBundleURL,
            minimumOSVersionOverride: minimumOSVersionOverride
        )
        var issues = minimumOSIssues(metadata, hostOSVersion: hostOSVersion)
        if !metadata.hasValidBundleIdentifier {
            issues.append(PreSignIssue(
                severity: .error,
                code: .invalidBundleIdentifier,
                message: "The application bundle does not declare a valid CFBundleIdentifier."
            ))
        }
        let executable = inspectMainExecutable(metadata, in: appBundleURL)
        issues.append(contentsOf: executable.issues)
        var encrypted = executable.isEncrypted
        if !encrypted, Self.containsEncryptedNestedMachO(in: appBundleURL) {
            encrypted = true
            issues.append(PreSignIssue(
                severity: .error,
                code: .fairPlayEncrypted,
                message: "An embedded framework or app extension inside \(metadata.displayName) "
                    + "is encrypted with FairPlay DRM."
            ))
        }
        return MainBundleAuditResult(
            metadata: metadata,
            encrypted: encrypted,
            architectures: executable.architectures,
            issues: issues
        )
    }

}

extension PreSignValidator {
    // swiftlint:disable:next function_parameter_count
    func auditMainProvisioning(
        data profileData: Data?,
        bundleIdentifier: String,
        deviceUDID: String?,
        customEntitlementsXML: String?,
        selectedAppGroups: [String]?,
        signingCertificateDER: Data?,
        evaluationDate: Date
    ) throws -> MainProvisioningAuditResult {
        guard let profileData else {
            return MainProvisioningAuditResult(match: nil, issues: [])
        }
        let validation = try validateProvisioningDevice(
            profileData,
            deviceUDID: deviceUDID,
            evaluationDate: evaluationDate
        )
        var issues = validation.issues
        issues.append(contentsOf: entitlementIssues(
            profileData: profileData,
            bundleIdentifier: bundleIdentifier,
            customEntitlementsXML: customEntitlementsXML,
            selectedAppGroups: selectedAppGroups
        ))
        if let signingCertificateDER {
            do {
                try SigningEntitlements.validateCertificate(signingCertificateDER, against: profileData)
            } catch {
                issues.append(PreSignIssue(
                    severity: .error,
                    code: .certificateNotAuthorized,
                    message: error.localizedDescription
                ))
            }
        }
        return MainProvisioningAuditResult(match: validation.match, issues: issues)
    }

}
