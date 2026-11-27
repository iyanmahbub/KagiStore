// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreDomain
import MachO
import Storage

/// Pre-sign compatibility, FairPlay DRM, UDID inclusion, and certificate health validator.
public struct PreSignValidator: Sendable {
    private let udidMatcher: UDIDMatcher

    public init(udidMatcher: UDIDMatcher = UDIDMatcher()) {
        self.udidMatcher = udidMatcher
    }

    /// Validates an unpacked `.app` bundle against the host OS version, FairPlay DRM state, provisioning UDID list, and certificate status.
    public func validate(
        appBundleURL: URL,
        hostOSVersion: String,
        deviceUDID: String? = nil,
        mobileProvisionData: Data? = nil,
        certificateExpirationDate: Date? = nil,
        revocationStatus: RevocationStatus? = nil,
        customEntitlementsXML: String? = nil,
        minimumOSVersionOverride: String? = nil,
        evaluationDate: Date = .now
    ) throws -> PreSignValidationReport {
        let infoURL = appBundleURL.appendingPathComponent("Info.plist")
        guard let infoData = try? Data(contentsOf: infoURL),
              let info = try? PropertyListSerialization.propertyList(from: infoData, format: nil) as? [String: Any] else {
            throw KagiError.invalidInput("Application bundle does not contain a readable Info.plist.")
        }

        let bundleID = (info["CFBundleIdentifier"] as? String) ?? "unknown.bundle"
        let displayName = (info["CFBundleDisplayName"] as? String)
            ?? (info["CFBundleName"] as? String)
            ?? appBundleURL.deletingPathExtension().lastPathComponent
        let version = (info["CFBundleShortVersionString"] as? String)
            ?? (info["CFBundleVersion"] as? String)
            ?? "1.0"
        // A deliberate downgrade replaces the bundle floor before compatibility is judged.
        let overriddenMinimum = minimumOSVersionOverride?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nilIfEmptyAndNumeric
        let minimumOS = overriddenMinimum ?? (info["MinimumOSVersion"] as? String)

        var issues: [PreSignIssue] = []

        // 1. Minimum iOS compatibility check
        if overriddenMinimum == nil, let minimumOS, !minimumOS.isEmpty,
           Self.compareVersions(hostOSVersion, isLessThan: minimumOS) {
            issues.append(PreSignIssue(
                severity: .error,
                code: .minimumOSIncompatible,
                message: "\(displayName) requires iOS \(minimumOS) or newer (current device runs iOS \(hostOSVersion))."
            ))
        }

        // 2. Executable presence & FairPlay App Store encryption detection
        var encrypted = false
        if let execName = info["CFBundleExecutable"] as? String, !execName.isEmpty {
            let execURL = appBundleURL.appendingPathComponent(execName)
            if let execData = try? Data(contentsOf: execURL) {
                encrypted = (try? TweakDependencyInspector.isFairPlayEncrypted(machOData: execData)) ?? false
                if encrypted {
                    issues.append(PreSignIssue(
                        severity: .error,
                        code: .fairPlayEncrypted,
                        message: "\(displayName) is encrypted with Apple FairPlay DRM and must be decrypted before signing."
                    ))
                }
            } else {
                issues.append(PreSignIssue(
                    severity: .error,
                    code: .missingExecutable,
                    message: "Missing main executable binary '\(execName)' inside \(appBundleURL.lastPathComponent)."
                ))
            }
        } else {
            issues.append(PreSignIssue(
                severity: .error,
                code: .missingExecutable,
                message: "Application Info.plist does not declare CFBundleExecutable."
            ))
        }

        // Also inspect embedded frameworks/extensions for FairPlay encryption
        if !encrypted, Self.containsEncryptedNestedMachO(in: appBundleURL) {
            encrypted = true
            issues.append(PreSignIssue(
                severity: .error,
                code: .fairPlayEncrypted,
                message: "An embedded framework or app extension inside \(displayName) is encrypted with FairPlay DRM."
            ))
        }

        // 3. Provisioning profile UDID inclusion, expiration, and entitlements check
        var udidMatch: UDIDMatchResult?
        if let mobileProvisionData {
            let match = try udidMatcher.evaluate(mobileProvisionData: mobileProvisionData, deviceUDID: deviceUDID)
            udidMatch = match

            if let profileExp = match.expirationDate, profileExp <= evaluationDate {
                issues.append(PreSignIssue(
                    severity: .error,
                    code: .expiredProfile,
                    message: "The provisioning profile expired on \(profileExp.formatted(date: .abbreviated, time: .omitted))."
                ))
            }

            if let normalizedUDID = UDIDMatcher.normalizeUDID(deviceUDID),
               !normalizedUDID.isEmpty,
               !match.isDeviceIncluded {
                issues.append(PreSignIssue(
                    severity: .error,
                    code: .deviceUDIDMissing,
                    message: "Device UDID \(normalizedUDID) is not included in the provisioning profile's ProvisionedDevices list."
                ))
            }

            if let customEntitlementsXML, !customEntitlementsXML.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let unauthorized = Self.findUnauthorizedAppGroups(
                    customEntitlementsXML: customEntitlementsXML,
                    authorizedGroups: match.appGroups
                )
                if !unauthorized.isEmpty {
                    issues.append(PreSignIssue(
                        severity: .warning,
                        code: .unauthorizedEntitlement,
                        message: "Custom entitlements include App Group(s) not listed in the profile: \(unauthorized.joined(separator: ", "))."
                    ))
                }
            }
        }

        // 4. Certificate expiration & OCSP revocation status
        if let certificateExpirationDate, certificateExpirationDate <= evaluationDate {
            issues.append(PreSignIssue(
                severity: .error,
                code: .expiredCertificate,
                message: "The signing certificate expired on \(certificateExpirationDate.formatted(date: .abbreviated, time: .omitted))."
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

        return PreSignValidationReport(
            bundleIdentifier: bundleID,
            displayName: displayName,
            version: version,
            minimumOSVersion: minimumOS,
            isFairPlayEncrypted: encrypted,
            issues: issues,
            udidMatch: udidMatch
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

    private static func containsEncryptedNestedMachO(in appBundleURL: URL) -> Bool {
        let fm = FileManager.default
        let nestedDirs = ["Frameworks", "PlugIns", "Extensions"].map { appBundleURL.appendingPathComponent($0, isDirectory: true) }
        for dir in nestedDirs where fm.fileExists(atPath: dir.path) {
            guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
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
                       let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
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

    private static func findUnauthorizedAppGroups(
        customEntitlementsXML: String,
        authorizedGroups: [String]
    ) -> [String] {
        guard let data = customEntitlementsXML.data(using: .utf8),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let requestedGroups = plist["com.apple.security.application-groups"] as? [String] else {
            return []
        }
        let allowed = Set(authorizedGroups)
        if allowed.isEmpty {
            return requestedGroups
        }
        return requestedGroups.filter { !allowed.contains($0) }
    }
}


private extension String {
    /// Returns a trimmed dotted-numeric version, or nil when the value is empty or malformed.
    var nilIfEmptyAndNumeric: String? {
        guard !isEmpty, split(separator: ".", omittingEmptySubsequences: false).allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }) else {
            return nil
        }
        return self
    }
}
