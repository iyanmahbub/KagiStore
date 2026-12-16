// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation

/// Checks the provisioning and bundle-identity postconditions the signer must preserve.
/// Cryptographic CodeDirectory/resource integrity is checked separately on the final IPA.
enum SignedBundlePostconditionVerifier {
    struct VerificationContext {
        let mainProfileData: Data
        let extensionProfiles: [ExtensionProvisioningAssignment]
        let strippedExtensionIdentifiers: [String]
        let removeUncoveredExtensions: Bool
        let originalBundleIdentifier: String
        let effectiveBundleIdentifier: String
        let deviceUDID: String?
        let signingCertificateDER: Data?

        var mainTeamIdentifier: String? {
            SignedBundlePostconditionVerifier.teamIdentifier(in: mainProfileData)
        }
    }

    static func expectedRetainedExtensionIdentifiers(
        appBundleURL: URL,
        mainProfileData: Data,
        extensionProfiles: [ExtensionProvisioningAssignment],
        strippedExtensionIdentifiers: [String],
        removeUncoveredExtensions: Bool,
        originalBundleIdentifier: String,
        effectiveBundleIdentifier: String,
        deviceUDID: String?,
        signingCertificateDER: Data?
    ) throws -> Set<String> {
        let context = VerificationContext(
            mainProfileData: mainProfileData,
            extensionProfiles: extensionProfiles,
            strippedExtensionIdentifiers: strippedExtensionIdentifiers,
            removeUncoveredExtensions: removeUncoveredExtensions,
            originalBundleIdentifier: originalBundleIdentifier,
            effectiveBundleIdentifier: effectiveBundleIdentifier,
            deviceUDID: deviceUDID,
            signingCertificateDER: signingCertificateDER
        )
        var expected = Set<String>()
        for extensionURL in extensionBundles(in: appBundleURL) {
            let identifier = try extensionIdentifier(at: extensionURL)
            let fileName = extensionURL.lastPathComponent
            let sourceIdentifier = originalIdentifier(identifier, context: context)
            if isStripped(identifier, sourceIdentifier: sourceIdentifier, fileName: fileName,
                          identifiers: context.strippedExtensionIdentifiers) {
                continue
            }
            guard let profileData = try selectedProfile(
                for: identifier,
                sourceIdentifier: sourceIdentifier,
                fileName: fileName,
                context: context
            ) else {
                continue
            }
            try validateProfile(profileData, for: identifier, context: context)
            guard expected.insert(identifier).inserted else {
                throw KagiError.invalidInput(
                    "More than one app extension declares the bundle identifier \(identifier)."
                )
            }
        }
        return expected
    }

    static func verify(
        appBundleURL: URL,
        mainProfileData: Data,
        expectedBundleIdentifier: String,
        expectedRetainedExtensionIdentifiers: Set<String>,
        extensionProfiles: [ExtensionProvisioningAssignment],
        strippedExtensionIdentifiers: [String],
        removeUncoveredExtensions: Bool,
        originalBundleIdentifier: String,
        effectiveBundleIdentifier: String,
        deviceUDID: String?,
        signingCertificateDER: Data?,
        customEntitlementsXML: String? = nil,
        selectedAppGroups: [String]? = nil
    ) throws {
        let context = VerificationContext(
            mainProfileData: mainProfileData,
            extensionProfiles: extensionProfiles,
            strippedExtensionIdentifiers: strippedExtensionIdentifiers,
            removeUncoveredExtensions: removeUncoveredExtensions,
            originalBundleIdentifier: originalBundleIdentifier,
            effectiveBundleIdentifier: effectiveBundleIdentifier,
            deviceUDID: deviceUDID,
            signingCertificateDER: signingCertificateDER
        )
        try verifyRootBundle(
            at: appBundleURL,
            expectedBundleIdentifier: expectedBundleIdentifier,
            context: context,
            customEntitlementsXML: customEntitlementsXML,
            selectedAppGroups: selectedAppGroups
        )
        let actualIdentifiers = try extensionBundles(in: appBundleURL).map {
            try verifyExtension(at: $0, context: context)
        }
        let actualSet = Set(actualIdentifiers)
        guard actualIdentifiers.count == actualSet.count,
              actualSet == expectedRetainedExtensionIdentifiers else {
            let missing = expectedRetainedExtensionIdentifiers.subtracting(actualSet).sorted()
            let unexpected = actualSet.subtracting(expectedRetainedExtensionIdentifiers).sorted()
            let missingDetails = missing.joined(separator: ", ")
            let unexpectedDetails = unexpected.joined(separator: ", ")
            throw KagiError.invalidInput(
                "Signed extension preservation verification failed. "
                    + "Missing: \(missingDetails); unexpected: \(unexpectedDetails)."
            )
        }
    }

    static func selectedProfile(
        for identifier: String,
        sourceIdentifier: String?,
        fileName: String,
        context: VerificationContext
    ) throws -> Data? {
        if let assignment = try ExtensionProvisioningAssignmentResolver.resolve(
            bundleIdentifier: identifier,
            sourceBundleIdentifier: sourceIdentifier,
            bundleFileName: fileName,
            assignments: context.extensionProfiles
        ) {
            return try Data(contentsOf: assignment.mobileProvisionURL)
        }
        if isAuthorized(
            context.mainProfileData,
            for: identifier,
            deviceUDID: context.deviceUDID,
            signingCertificateDER: context.signingCertificateDER
        ) {
            return context.mainProfileData
        }
        guard context.removeUncoveredExtensions else {
            throw SigningEntitlements.ValidationError.missingOrInvalidExtensionProfile(bundleID: identifier)
        }
        return nil
    }

    private static func validateProfile(
        _ profileData: Data,
        for identifier: String,
        context: VerificationContext
    ) throws {
        do {
            try SigningEntitlements.validateProfile(
                profileData,
                bundleIdentifier: identifier,
                deviceUDID: context.deviceUDID
            )
            if let signingCertificateDER = context.signingCertificateDER {
                try SigningEntitlements.validateCertificate(signingCertificateDER, against: profileData)
            }
        } catch {
            throw KagiError.invalidInput(
                "The selected provisioning profile for extension \(identifier) is invalid: "
                    + error.localizedDescription
            )
        }
        guard teamIdentifier(in: profileData) == context.mainTeamIdentifier else {
            throw KagiError.invalidInput(
                "Extension \(identifier) must use a provisioning profile from the main app's developer team."
            )
        }
    }

    private static func isAuthorized(
        _ profileData: Data,
        for bundleIdentifier: String,
        deviceUDID: String?,
        signingCertificateDER: Data?
    ) -> Bool {
        do {
            try SigningEntitlements.validateProfile(
                profileData,
                bundleIdentifier: bundleIdentifier,
                deviceUDID: deviceUDID
            )
            if let signingCertificateDER {
                try SigningEntitlements.validateCertificate(signingCertificateDER, against: profileData)
            }
            return true
        } catch {
            return false
        }
    }

    static func extensionIdentifier(at extensionURL: URL) throws -> String {
        let fileName = extensionURL.lastPathComponent
        let info = try infoPlist(at: extensionURL)
        guard let identifier = info["CFBundleIdentifier"] as? String,
              PreSignValidator.isValidBundleIdentifier(identifier) else {
            throw KagiError.invalidInput(
                "App extension \(fileName) has a missing or invalid bundle identifier."
            )
        }
        return identifier
    }

    static func teamIdentifier(in profileData: Data) -> String? {
        guard let profile = try? MobileProvisionParser.propertyList(from: profileData) else { return nil }
        let entitlements = profile["Entitlements"] as? [String: Any] ?? [:]
        return (profile["TeamIdentifier"] as? [String])?.first
            ?? (entitlements["com.apple.developer.team-identifier"] as? String)
            ?? (entitlements["application-identifier"] as? String)
                .flatMap { $0.split(separator: ".", maxSplits: 1).first.map(String.init) }
    }

    static func infoPlist(at bundleURL: URL) throws -> [String: Any] {
        let url = bundleURL.appendingPathComponent("Info.plist")
        guard let data = try? Data(contentsOf: url),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw KagiError.invalidInput(
                "A signed app bundle has an unreadable Info.plist: \(bundleURL.lastPathComponent)."
            )
        }
        return info
    }

    static func extensionBundles(in appBundleURL: URL) -> [URL] {
        var bundles: [URL] = []
        for folder in ["PlugIns", "Extensions"] {
            let directory = appBundleURL.appendingPathComponent(folder, isDirectory: true)
            guard let enumerator = FileManager.default.enumerator(
                at: directory,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for case let url as URL in enumerator {
                guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                      values.isDirectory == true, values.isSymbolicLink != true,
                      url.pathExtension.lowercased() == "appex" else { continue }
                bundles.append(url)
            }
        }
        return bundles.sorted { $0.path < $1.path }
    }

    static func originalIdentifier(
        _ identifier: String,
        context: VerificationContext
    ) -> String? {
        guard identifier == context.effectiveBundleIdentifier
                || identifier.hasPrefix(context.effectiveBundleIdentifier + ".") else { return nil }
        return context.originalBundleIdentifier
            + String(identifier.dropFirst(context.effectiveBundleIdentifier.count))
    }

    static func isStripped(
        _ identifier: String,
        sourceIdentifier: String?,
        fileName: String,
        identifiers: [String]
    ) -> Bool {
        identifiers.contains { $0 == identifier || $0 == sourceIdentifier || $0 == fileName }
    }
}
