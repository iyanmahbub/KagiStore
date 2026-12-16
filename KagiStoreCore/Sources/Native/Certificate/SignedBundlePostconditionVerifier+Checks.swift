// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation

extension SignedBundlePostconditionVerifier {
    static func verifyRootBundle(
        at appBundleURL: URL,
        expectedBundleIdentifier: String,
        context: VerificationContext,
        customEntitlementsXML: String?,
        selectedAppGroups: [String]?
    ) throws {
        let rootInfo = try infoPlist(at: appBundleURL)
        guard rootInfo["CFBundleIdentifier"] as? String == expectedBundleIdentifier else {
            throw KagiError.invalidInput("The signed app bundle identifier does not match the requested identifier.")
        }
        try verifyProfile(
            context.mainProfileData,
            embeddedAt: appBundleURL,
            bundleIdentifier: expectedBundleIdentifier,
            expectedTeam: context.mainTeamIdentifier,
            deviceUDID: context.deviceUDID,
            signingCertificateDER: context.signingCertificateDER
        )
        try verifyEmbeddedEntitlements(
            profileData: context.mainProfileData,
            bundleURL: appBundleURL,
            bundleIdentifier: expectedBundleIdentifier,
            customEntitlementsXML: customEntitlementsXML,
            selectedAppGroups: selectedAppGroups
        )
    }

    static func verifyExtension(
        at extensionURL: URL,
        context: VerificationContext
    ) throws -> String {
        let identifier = try extensionIdentifier(at: extensionURL)
        let fileName = extensionURL.lastPathComponent
        let sourceIdentifier = originalIdentifier(identifier, context: context)
        guard !isStripped(identifier, sourceIdentifier: sourceIdentifier, fileName: fileName,
                          identifiers: context.strippedExtensionIdentifiers) else {
            throw KagiError.invalidInput("An extension selected for removal is still present: \(identifier).")
        }
        guard let profileData = try selectedProfile(
            for: identifier,
            sourceIdentifier: sourceIdentifier,
            fileName: fileName,
            context: context
        ) else {
            throw KagiError.invalidInput("An unauthorized extension remained in the signed bundle: \(identifier).")
        }
        try verifyProfile(
            profileData,
            embeddedAt: extensionURL,
            bundleIdentifier: identifier,
            expectedTeam: context.mainTeamIdentifier,
            deviceUDID: context.deviceUDID,
            signingCertificateDER: context.signingCertificateDER
        )
        try verifyEmbeddedEntitlements(
            profileData: profileData,
            bundleURL: extensionURL,
            bundleIdentifier: identifier
        )
        return identifier
    }

    private static func verifyEmbeddedEntitlements(
        profileData: Data,
        bundleURL: URL,
        bundleIdentifier: String,
        customEntitlementsXML: String? = nil,
        selectedAppGroups: [String]? = nil
    ) throws {
        let info = try infoPlist(at: bundleURL)
        guard let executableName = info["CFBundleExecutable"] as? String,
              !executableName.isEmpty,
              !executableName.contains("/"),
              !executableName.contains("\\") else {
            throw KagiError.invalidInput(
                "The signed bundle \(bundleIdentifier) does not declare a safe executable for entitlement verification."
            )
        }
        try CoreSigningIntegrityVerifier.verifyEmbeddedEntitlements(
            at: bundleURL.appendingPathComponent(executableName),
            profileData: profileData,
            bundleIdentifier: bundleIdentifier,
            customEntitlementsXML: customEntitlementsXML,
            selectedAppGroups: selectedAppGroups
        )
    }

    static func verifyProfile(
        _ profileData: Data,
        embeddedAt bundleURL: URL,
        bundleIdentifier: String,
        expectedTeam: String?,
        deviceUDID: String?,
        signingCertificateDER: Data?
    ) throws {
        let embeddedURL = bundleURL.appendingPathComponent("embedded.mobileprovision")
        guard let embeddedData = try? Data(contentsOf: embeddedURL), embeddedData == profileData else {
            throw KagiError.invalidInput(
                "The signed bundle \(bundleIdentifier) does not contain the provisioning profile selected for it."
            )
        }
        do {
            try SigningEntitlements.validateProfile(
                profileData,
                bundleIdentifier: bundleIdentifier,
                deviceUDID: deviceUDID
            )
            guard let expectedTeam,
                  teamIdentifier(in: profileData) == expectedTeam else {
                throw KagiError.invalidInput(
                    "The provisioning profile for \(bundleIdentifier) has a missing or mismatched developer team."
                )
            }
            if let signingCertificateDER {
                try SigningEntitlements.validateCertificate(signingCertificateDER, against: profileData)
            }
        } catch {
            throw KagiError.invalidInput(
                "Post-sign provisioning verification failed for \(bundleIdentifier): "
                    + error.localizedDescription
            )
        }
    }
}
