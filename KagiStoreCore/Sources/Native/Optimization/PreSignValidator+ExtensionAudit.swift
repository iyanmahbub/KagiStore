// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreMachO
import Storage

struct PreSignExtensionAuditConfiguration {
    let hostOSVersion: String
    let deviceUDID: String?
    let mainProvisionData: Data?
    let extensionProfileData: [String: Data]
    let strippedExtensionIdentifiers: [String]
    let removeUncoveredExtensions: Bool
    let originalBundleIdentifier: String?
    let effectiveBundleIdentifier: String?
    let minimumOSVersionOverride: String?
    let signingCertificateDER: Data?
    let evaluationDate: Date
}

private struct ExtensionAuditIdentity {
    let bundleIdentifier: String
    let fileName: String
    let isStripped: Bool
    let assignedProfile: Data?
    let mainProfileCoversExtension: Bool
    let willBeRemoved: Bool

    var issueSeverity: PreSignIssue.Severity {
        willBeRemoved ? .warning : .error
    }
}

extension PreSignValidator {
    func auditExtensions(
        in appBundleURL: URL,
        configuration: PreSignExtensionAuditConfiguration
    ) -> (issues: [PreSignIssue], count: Int) {
        let extensionURLs = extensionBundleURLs(in: appBundleURL)
        let issues = extensionURLs.flatMap { auditExtension(at: $0, configuration: configuration) }
        return (issues: issues, count: extensionURLs.count)
    }

    static func isValidBundleIdentifier(_ identifier: String) -> Bool {
        let components = identifier.split(separator: ".", omittingEmptySubsequences: false)
        guard components.count >= 2 else { return false }
        return components.allSatisfy { component in
            !component.isEmpty
                && component.first != "-"
                && component.last != "-"
                && component.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        }
    }

    private func extensionBundleURLs(in appBundleURL: URL) -> [URL] {
        let fileManager = FileManager.default
        var extensionURLs: [URL] = []
        var seenPaths = Set<String>()
        for folderName in ["PlugIns", "Extensions"] {
            let folderURL = appBundleURL.appendingPathComponent(folderName, isDirectory: true)
            guard let items = try? fileManager.contentsOfDirectory(
                at: folderURL,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            ) else {
                continue
            }
            for item in items where item.pathExtension.lowercased() == "appex" {
                let path = item.standardizedFileURL.path
                if seenPaths.insert(path).inserted { extensionURLs.append(item) }
            }
        }
        return extensionURLs
    }

    private func auditExtension(
        at extensionURL: URL,
        configuration: PreSignExtensionAuditConfiguration
    ) -> [PreSignIssue] {
        let fileName = extensionURL.lastPathComponent
        let values = try? extensionURL.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values?.isDirectory == true,
              values?.isSymbolicLink != true,
              let info = extensionInfoPlist(at: extensionURL) else {
            let stripped = isExtensionStripped(
                identifier: nil,
                fileName: fileName,
                configuration: configuration
            )
            return [PreSignIssue(
                severity: stripped ? .warning : .error,
                code: .extensionBundleInvalid,
                message: "Extension \(fileName) does not contain a readable Info.plist."
            )]
        }

        guard let identifier = info["CFBundleIdentifier"] as? String,
              Self.isValidBundleIdentifier(identifier) else {
            let stripped = isExtensionStripped(
                identifier: nil,
                fileName: fileName,
                configuration: configuration
            )
            return [PreSignIssue(
                severity: stripped ? .warning : .error,
                code: .extensionBundleInvalid,
                message: "Extension \(fileName) does not declare a valid CFBundleIdentifier."
            )]
        }

        let identity = extensionIdentity(
            identifier: identifier,
            fileName: fileName,
            configuration: configuration
        )
        var issues = extensionExecutableIssues(
            at: extensionURL,
            info: info,
            identity: identity,
            configuration: configuration
        )
        issues.append(contentsOf: extensionProvisioningIssues(identity, configuration: configuration))
        return issues
    }

    private func extensionInfoPlist(at extensionURL: URL) -> [String: Any]? {
        let infoURL = extensionURL.appendingPathComponent("Info.plist")
        guard let data = try? Data(contentsOf: infoURL),
              let info = try? PropertyListSerialization.propertyList(
                from: data,
                options: [],
                format: nil
              ) as? [String: Any] else {
            return nil
        }
        return info
    }

    private func extensionIdentity(
        identifier: String,
        fileName: String,
        configuration: PreSignExtensionAuditConfiguration
    ) -> ExtensionAuditIdentity {
        let stripped = isExtensionStripped(
            identifier: identifier,
            fileName: fileName,
            configuration: configuration
        )
        let sourceIdentifier = originalIdentifier(
            for: identifier,
            originalBundleIdentifier: configuration.originalBundleIdentifier,
            effectiveBundleIdentifier: configuration.effectiveBundleIdentifier
        )
        let aliases = [identifier, sourceIdentifier, fileName].compactMap { $0 }
        let assignedProfile = aliases.compactMap { configuration.extensionProfileData[$0] }.first
        let mainProfileCoversExtension = mainProfileCovers(
            identifier: identifier,
            configuration: configuration
        )
        let removedForMissingProfile = configuration.removeUncoveredExtensions
            && assignedProfile == nil
            && (configuration.mainProvisionData == nil || !mainProfileCoversExtension)
        return ExtensionAuditIdentity(
            bundleIdentifier: identifier,
            fileName: fileName,
            isStripped: stripped,
            assignedProfile: assignedProfile,
            mainProfileCoversExtension: mainProfileCoversExtension,
            willBeRemoved: stripped || removedForMissingProfile
        )
    }

    private func extensionExecutableIssues( // swiftlint:disable:this function_body_length
        at extensionURL: URL,
        info: [String: Any],
        identity: ExtensionAuditIdentity,
        configuration: PreSignExtensionAuditConfiguration
    ) -> [PreSignIssue] {
        guard let executableName = info["CFBundleExecutable"] as? String,
              !executableName.isEmpty,
              executableName != ".",
              executableName != "..",
              !executableName.contains("/"),
              !executableName.contains("\\"),
              !executableName.contains("\0") else {
            return [PreSignIssue(
                severity: identity.issueSeverity,
                code: .extensionBundleInvalid,
                message: "Extension \(identity.bundleIdentifier) does not declare a safe executable name."
            )]
        }

        let executableURL = extensionURL.appendingPathComponent(executableName)
        guard let executableData = try? Data(contentsOf: executableURL) else {
            return [PreSignIssue(
                severity: identity.issueSeverity,
                code: .extensionBundleInvalid,
                message: "Extension \(identity.bundleIdentifier) is missing its declared executable."
            )]
        }

        var issues: [PreSignIssue] = []
        do {
            let inspection = try TweakDependencyInspector().inspect(machOData: executableData)
            if !inspection.architectures.contains("arm64") {
                issues.append(PreSignIssue(
                    severity: identity.issueSeverity,
                    code: .unsupportedArchitecture,
                    message: "Extension \(identity.bundleIdentifier) has no arm64 slice. Found: "
                        + "\(inspection.architectures.joined(separator: ", "))."
                ))
            }
        } catch {
            issues.append(PreSignIssue(
                severity: identity.issueSeverity,
                code: .malformedMachO,
                message: "The executable for extension \(identity.bundleIdentifier) is not a valid Mach-O binary."
            ))
        }

        if (try? TweakDependencyInspector.isFairPlayEncrypted(machOData: executableData)) == true {
            issues.append(PreSignIssue(
                severity: identity.issueSeverity,
                code: .fairPlayEncrypted,
                message: "Extension \(identity.bundleIdentifier) is encrypted with FairPlay DRM."
            ))
        }

        let minimumOS = configuration.minimumOSVersionOverride?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nilIfEmptyAndNumeric ?? (info["MinimumOSVersion"] as? String)
        if let minimumOS,
           PreSignValidator.compareVersions(configuration.hostOSVersion, isLessThan: minimumOS) {
            issues.append(PreSignIssue(
                severity: identity.issueSeverity,
                code: .minimumOSIncompatible,
                message: "Extension \(identity.bundleIdentifier) requires iOS \(minimumOS) or newer."
            ))
        }
        return issues
    }
}

extension PreSignValidator {
    private func mainProfileCovers(
        identifier: String,
        configuration: PreSignExtensionAuditConfiguration
    ) -> Bool {
        guard let profileData = configuration.mainProvisionData else { return false }
        do {
            try SigningEntitlements.validateProfile(
                profileData,
                bundleIdentifier: identifier,
                deviceUDID: configuration.deviceUDID,
                evaluationDate: configuration.evaluationDate
            )
            return true
        } catch {
            return false
        }
    }

    private func extensionProvisioningIssues(
        _ identity: ExtensionAuditIdentity,
        configuration: PreSignExtensionAuditConfiguration
    ) -> [PreSignIssue] {
        guard !identity.isStripped,
              let mainProvisionData = configuration.mainProvisionData else {
            return []
        }
        if let assignedProfile = identity.assignedProfile {
            return assignedProfileIssues(
                assignedProfile,
                identifier: identity.bundleIdentifier,
                mainProvisionData: mainProvisionData,
                configuration: configuration
            )
        }
        guard identity.mainProfileCoversExtension else {
            let severity: PreSignIssue.Severity = configuration.removeUncoveredExtensions ? .warning : .error
            let action = configuration.removeUncoveredExtensions
                ? "will be removed"
                : "needs a profile or must be stripped"
            return [PreSignIssue(
                severity: severity,
                code: .extensionProfileMissing,
                message: "Extension \(identity.bundleIdentifier) is not authorized by the main profile and \(action)."
            )]
        }
        let fallbackNotice = PreSignIssue(
            severity: .warning,
            code: .extensionProfileFallback,
            message: "Extension \(identity.bundleIdentifier) has no extension-specific profile; "
                + "the selected main profile authorizes it and will be used."
        )
        return [fallbackNotice] + mainProfileCertificateIssues(
            mainProvisionData,
            identifier: identity.bundleIdentifier,
            certificateDER: configuration.signingCertificateDER
        )
    }

    private func assignedProfileIssues(
        _ profileData: Data,
        identifier: String,
        mainProvisionData: Data,
        configuration: PreSignExtensionAuditConfiguration
    ) -> [PreSignIssue] {
        do {
            try SigningEntitlements.validateProfile(
                profileData,
                bundleIdentifier: identifier,
                deviceUDID: configuration.deviceUDID,
                evaluationDate: configuration.evaluationDate
            )
        } catch {
            return [PreSignIssue(
                severity: .error,
                code: .extensionProfileInvalid,
                message: "Profile validation failed for extension \(identifier): \(error.localizedDescription)"
            )]
        }

        guard let mainTeam = Self.teamIdentifier(in: mainProvisionData),
              let extensionTeam = Self.teamIdentifier(in: profileData),
              mainTeam == extensionTeam else {
            return [PreSignIssue(
                severity: .error,
                code: .extensionProfileInvalid,
                message: "Extension \(identifier) must use a profile from the main app's developer team."
            )]
        }
        return mainProfileCertificateIssues(
            profileData,
            identifier: identifier,
            certificateDER: configuration.signingCertificateDER
        )
    }

    private func mainProfileCertificateIssues(
        _ profileData: Data,
        identifier: String,
        certificateDER: Data?
    ) -> [PreSignIssue] {
        guard let certificateDER else { return [] }
        do {
            try SigningEntitlements.validateCertificate(certificateDER, against: profileData)
            return []
        } catch {
            return [PreSignIssue(
                severity: .error,
                code: .certificateNotAuthorized,
                message: "The signing certificate is not authorized by the profile for extension \(identifier)."
            )]
        }
    }

    private func isExtensionStripped(
        identifier: String?,
        fileName: String,
        configuration: PreSignExtensionAuditConfiguration
    ) -> Bool {
        var candidates = [fileName]
        if let identifier {
            candidates.append(identifier)
            if let sourceIdentifier = originalIdentifier(
                for: identifier,
                originalBundleIdentifier: configuration.originalBundleIdentifier,
                effectiveBundleIdentifier: configuration.effectiveBundleIdentifier
            ) {
                candidates.append(sourceIdentifier)
            }
        }
        let candidateSet = Set(candidates)
        return configuration.strippedExtensionIdentifiers.contains { candidateSet.contains($0) }
    }

    private func originalIdentifier(
        for identifier: String,
        originalBundleIdentifier: String?,
        effectiveBundleIdentifier: String?
    ) -> String? {
        guard let originalBundleIdentifier,
              let effectiveBundleIdentifier,
              identifier == effectiveBundleIdentifier
                || identifier.hasPrefix(effectiveBundleIdentifier + ".") else {
            return nil
        }
        let suffix = String(identifier.dropFirst(effectiveBundleIdentifier.count))
        return originalBundleIdentifier + suffix
    }

    private static func teamIdentifier(in profileData: Data) -> String? {
        guard let profile = try? MobileProvisionParser.propertyList(from: profileData) else { return nil }
        let entitlements = profile["Entitlements"] as? [String: Any] ?? [:]
        return (profile["TeamIdentifier"] as? [String])?.first
            ?? (entitlements["com.apple.developer.team-identifier"] as? String)
            ?? (entitlements["application-identifier"] as? String)
                .flatMap { $0.split(separator: ".", maxSplits: 1).first.map(String.init) }
    }

    static func containsEncryptedNestedMachO(in appBundleURL: URL) -> Bool {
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
                } else if ext == "framework" {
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
