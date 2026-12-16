// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import SigningModels

extension CertificateSigningService {
    // MARK: - Extension Provisioning

    func signOrFilterAppExtensions(
        in appBundleURL: URL,
        context: ExtensionSigningContext
    ) throws {
        guard let mainTeamIdentifier = Self.teamIdentifier(in: context.mainProvisionData) else {
            throw KagiError.invalidInput("The main provisioning profile does not include a developer team identifier.")
        }

        for extensionURL in appExtensionBundles(in: appBundleURL, fileManager: context.fileManager) {
            try signOrFilterExtension(
                at: extensionURL,
                mainTeamIdentifier: mainTeamIdentifier,
                context: context
            )
        }
    }

    private func appExtensionBundles(in appBundleURL: URL, fileManager: FileManager) -> [URL] {
        var bundles: [URL] = []
        for folder in ["PlugIns", "Extensions"] {
            let directory = appBundleURL.appendingPathComponent(folder, isDirectory: true)
            guard fileManager.fileExists(atPath: directory.path),
                  let enumerator = fileManager.enumerator(
                    at: directory,
                    includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                    options: [.skipsHiddenFiles]
                  ) else {
                continue
            }
            for case let bundleURL as URL in enumerator {
                guard let values = try? bundleURL.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                      values.isSymbolicLink != true,
                      values.isDirectory == true,
                      bundleURL.pathExtension.lowercased() == "appex" else {
                    continue
                }
                bundles.append(bundleURL)
            }
        }
        return bundles.sorted { $0.pathComponents.count > $1.pathComponents.count }
    }

    private func signOrFilterExtension(
        at extensionURL: URL,
        mainTeamIdentifier: String,
        context: ExtensionSigningContext
    ) throws {
        let bundleIdentifier = Self.extensionBundleIdentifier(at: extensionURL)
        let fileName = extensionURL.lastPathComponent
        let sourceIdentifier = originalIdentifier(for: bundleIdentifier, context: context)
        if isExplicitlyStripped(
            bundleIdentifier: bundleIdentifier,
            sourceIdentifier: sourceIdentifier,
            fileName: fileName,
            context: context
        ) {
            try context.fileManager.removeItem(at: extensionURL)
            return
        }
        let assignment = try ExtensionProvisioningAssignmentResolver.resolve(
            bundleIdentifier: bundleIdentifier,
            sourceBundleIdentifier: sourceIdentifier,
            bundleFileName: fileName,
            assignments: context.extensionProfiles
        )

        guard let assignment else {
            // The extension profile picker explicitly offers "Use main profile if authorized".
            // Resolve that fallback in the signer too, using the same strict profile, device,
            // team, and certificate checks as an assigned profile. A missing assignment alone
            // is not a reason to strip an extension that the selected main profile authorizes.
            let mainProfile = context.mainProvisionData
            if !mainProfile.isEmpty,
               Self.teamIdentifier(in: mainProfile) == mainTeamIdentifier,
               isProfileAuthorized(
                    mainProfile,
                    for: bundleIdentifier,
                    context: context
               ) {
                try signExtension(
                    at: extensionURL,
                    bundleIdentifier: bundleIdentifier,
                    profileData: mainProfile,
                    context: context,
                    failureMessage: "Failed to sign extension \(fileName) with the main app profile."
                )
                return
            }
            if context.removeUncoveredExtensions {
                try context.fileManager.removeItem(at: extensionURL)
                return
            }
            throw SigningEntitlements.ValidationError.missingOrInvalidExtensionProfile(bundleID: bundleIdentifier)
        }
        try signAssignedExtension(
            assignment,
            at: extensionURL,
            bundleIdentifier: bundleIdentifier,
            mainTeamIdentifier: mainTeamIdentifier,
            context: context
        )
    }

    private func isProfileAuthorized(
        _ profileData: Data,
        for bundleIdentifier: String,
        context: ExtensionSigningContext
    ) -> Bool {
        do {
            try SigningEntitlements.validateProfile(
                profileData,
                bundleIdentifier: bundleIdentifier,
                deviceUDID: context.deviceUDID
            )
            if let certificates = context.p12Certificates {
                try SigningEntitlements.validateCertificate(certificates.leaf, against: profileData)
            }
            return true
        } catch {
            return false
        }
    }

    private func signAssignedExtension(
        _ assignment: ExtensionProvisioningAssignment,
        at extensionURL: URL,
        bundleIdentifier: String,
        mainTeamIdentifier: String,
        context: ExtensionSigningContext
    ) throws {
        let fileName = extensionURL.lastPathComponent
        let profileData: Data
        do {
            profileData = try Data(contentsOf: assignment.mobileProvisionURL)
            guard Self.teamIdentifier(in: profileData) == mainTeamIdentifier else {
                throw SigningEntitlements.ValidationError.missingOrInvalidExtensionProfile(bundleID: bundleIdentifier)
            }
            try SigningEntitlements.validateProfile(
                profileData,
                bundleIdentifier: bundleIdentifier,
                deviceUDID: context.deviceUDID
            )
            if let certificates = context.p12Certificates {
                try SigningEntitlements.validateCertificate(certificates.leaf, against: profileData)
            }
        } catch {
            throw SigningEntitlements.ValidationError.missingOrInvalidExtensionProfile(bundleID: bundleIdentifier)
        }
        try signExtension(
            at: extensionURL,
            bundleIdentifier: bundleIdentifier,
            profileData: profileData,
            context: context,
            failureMessage: "Failed to sign extension \(fileName) with its profile."
        )
    }

    private func originalIdentifier(
        for identifier: String,
        context: ExtensionSigningContext
    ) -> String? {
        let effectiveBundleIdentifier = context.effectiveBundleIdentifier
        guard identifier == effectiveBundleIdentifier
                || identifier.hasPrefix(effectiveBundleIdentifier + ".") else {
            return nil
        }
        let suffix = String(identifier.dropFirst(effectiveBundleIdentifier.count))
        return context.originalBundleIdentifier + suffix
    }

    private func isExplicitlyStripped(
        bundleIdentifier: String,
        sourceIdentifier: String?,
        fileName: String,
        context: ExtensionSigningContext
    ) -> Bool {
        context.strippedExtensionIdentifiers.contains { identifier in
            identifier == bundleIdentifier || identifier == sourceIdentifier || identifier == fileName
        }
    }

    private static func extensionBundleIdentifier(at extensionURL: URL) -> String {
        let infoURL = extensionURL.appendingPathComponent("Info.plist")
        let info = (try? Data(contentsOf: infoURL))
            .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
        return (info?["CFBundleIdentifier"] as? String)
            ?? extensionURL.deletingPathExtension().lastPathComponent
    }

    private func signExtension(
        at extensionURL: URL,
        bundleIdentifier: String,
        profileData: Data,
        context: ExtensionSigningContext,
        failureMessage: String
    ) throws {
        try SigningEntitlements.validateProfile(
            profileData,
            bundleIdentifier: bundleIdentifier,
            deviceUDID: context.deviceUDID
        )
        if let certificates = context.p12Certificates {
            try SigningEntitlements.validateCertificate(certificates.leaf, against: profileData)
        }

        let extensionID = UUID().uuidString
        let profileURL = context.workDirectory.appendingPathComponent("ext-\(extensionID).mobileprovision")
        let entitlementsURL = context.workDirectory.appendingPathComponent("ext-\(extensionID).entitlements")
        try profileData.write(to: profileURL, options: .atomic)
        let entitlements = try SigningEntitlements.data(
            profileData: profileData,
            bundleIdentifier: bundleIdentifier
        )
        try entitlements.write(to: entitlementsURL, options: .atomic)

        let signed = zsignExecutor.signBundle(
            appPath: extensionURL.path,
            provisionPath: profileURL.path,
            p12Path: context.p12URL.path,
            p12Password: context.p12Password,
            entitlementsPath: entitlementsURL.path,
            customIdentifier: bundleIdentifier,
            customDisplayName: "",
            customVersion: "",
            adhoc: false,
            removeProvision: false
        )
        guard signed else { throw KagiError.invalidInput(failureMessage) }
    }

    private static func teamIdentifier(in profileData: Data) -> String? {
        guard let profile = try? MobileProvisionParser.propertyList(from: profileData) else { return nil }
        let entitlements = profile["Entitlements"] as? [String: Any] ?? [:]
        return (profile["TeamIdentifier"] as? [String])?.first
            ?? (entitlements["com.apple.developer.team-identifier"] as? String)
            ?? (entitlements["application-identifier"] as? String)
                .flatMap { $0.split(separator: ".", maxSplits: 1).first.map(String.init) }
    }
}
