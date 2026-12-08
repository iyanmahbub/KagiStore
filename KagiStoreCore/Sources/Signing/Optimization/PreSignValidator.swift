// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreMachO
import Storage

/// Pre-sign compatibility, FairPlay DRM, UDID inclusion, and certificate health validator.
public struct PreSignValidator: Sendable {
    private struct BundleMetadata {
        let bundleIdentifier: String
        let displayName: String
        let version: String
        let minimumOSVersion: String?
        let hasMinimumOSOverride: Bool
        let executableName: String?
    }

    private let udidMatcher: UDIDMatcher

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
        evaluationDate: Date = .now
    ) throws -> PreSignValidationReport {
        let metadata = try bundleMetadata(
            at: appBundleURL,
            minimumOSVersionOverride: minimumOSVersionOverride
        )
        var issues = minimumOSIssues(metadata, hostOSVersion: hostOSVersion)
        let executableResult = inspectMainExecutable(metadata, in: appBundleURL)
        issues.append(contentsOf: executableResult.issues)

        var encrypted = executableResult.isEncrypted
        if !encrypted, Self.containsEncryptedNestedMachO(in: appBundleURL) {
            encrypted = true
            issues.append(PreSignIssue(
                severity: .error,
                code: .fairPlayEncrypted,
                message: "An embedded framework or app extension inside \(metadata.displayName) "
                    + "is encrypted with FairPlay DRM."
            ))
        }

        var udidMatch: UDIDMatchResult?
        if let mobileProvisionData {
            let result = try validateProvisioningDevice(
                mobileProvisionData,
                deviceUDID: deviceUDID,
                evaluationDate: evaluationDate
            )
            udidMatch = result.match
            issues.append(contentsOf: result.issues)
            issues.append(contentsOf: entitlementIssues(
                profileData: mobileProvisionData,
                bundleIdentifier: metadata.bundleIdentifier,
                customEntitlementsXML: customEntitlementsXML,
                selectedAppGroups: selectedAppGroups
            ))
        }
        issues.append(contentsOf: certificateIssues(
            expirationDate: certificateExpirationDate,
            revocationStatus: revocationStatus,
            evaluationDate: evaluationDate
        ))

        return PreSignValidationReport(
            bundleIdentifier: metadata.bundleIdentifier,
            displayName: metadata.displayName,
            version: metadata.version,
            minimumOSVersion: metadata.minimumOSVersion,
            isFairPlayEncrypted: encrypted,
            issues: issues,
            udidMatch: udidMatch
        )
    }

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

        let bundleIdentifier = info["CFBundleIdentifier"] as? String ?? "unknown.bundle"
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
            displayName: displayName,
            version: version,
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
    ) -> (isEncrypted: Bool, issues: [PreSignIssue]) {
        guard let executableName = metadata.executableName, !executableName.isEmpty else {
            return (false, [missingExecutableIssue("Application Info.plist does not declare CFBundleExecutable.")])
        }
        let executableURL = appBundleURL.appendingPathComponent(executableName)
        guard let executableData = try? Data(contentsOf: executableURL) else {
            return (
                false,
                [missingExecutableIssue(
                    "Missing main executable binary '\(executableName)' inside "
                        + "\(appBundleURL.lastPathComponent)."
                )]
            )
        }
        let encrypted = (try? TweakDependencyInspector.isFairPlayEncrypted(machOData: executableData)) ?? false
        guard encrypted else { return (false, []) }
        return (
            true,
            [PreSignIssue(
                severity: .error,
                code: .fairPlayEncrypted,
                message: "\(metadata.displayName) is encrypted with Apple FairPlay DRM and must be "
                    + "decrypted before signing."
            )]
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

    private func certificateIssues(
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

    private static func containsEncryptedNestedMachO(in appBundleURL: URL) -> Bool {
        let fm = FileManager.default
        let nestedDirs = ["Frameworks", "PlugIns", "Extensions"].map {
            appBundleURL.appendingPathComponent($0, isDirectory: true)
        }
        for dir in nestedDirs where fm.fileExists(atPath: dir.path) {
            guard let items = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) else {
                continue
            }
            for item in items {
                let ext = item.pathExtension.lowercased()
                if ext == "dylib", let data = try? Data(contentsOf: item),
                   (try? TweakDependencyInspector.isFairPlayEncrypted(machOData: data)) == true {
                    return true
                } else if ext == "framework" || ext == "appex" {
                    let infoURL = item.appendingPathComponent("Info.plist")
                    if let data = try? Data(contentsOf: infoURL),
                       let plist = try? PropertyListSerialization.propertyList(
                        from: data,
                        format: nil
                       ) as? [String: Any],
                       let execName = plist["CFBundleExecutable"] as? String,
                       let binData = try? Data(contentsOf: item.appendingPathComponent(execName)),
                       (try? TweakDependencyInspector.isFairPlayEncrypted(machOData: binData)) == true {
                        return true
                    }
                }
            }
        }
        return false
    }
}

private extension String {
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
