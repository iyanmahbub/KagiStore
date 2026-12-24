//
//  SigningEligibility.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Preflight policy shared by signing engines. Profiles are authorization
/// artifacts: their CMS trust, bundle scope, and team must agree with the
/// imported signing identity for every independently provisioned nested app bundle before code is signed.
enum SigningEligibility {
    static func validate(
        identity: PKCS12Identity,
        profile: ProvisioningProfile,
        revocationStatus: RevocationStatus?,
        appInfo: AppBundleInfo,
        extensionProfiles: [ProvisioningProfile],
        deviceUDID: String?,
        profileAssignments: [String: String] = [:]
    ) throws {
        guard BundleIdentifierPolicy.isValid(appInfo.bundleIdentifier) else {
            throw StoreError.profileUnavailable("the main app has an invalid bundle identifier")
        }
        guard profile.isValid() else { throw StoreError.profileExpired }
        guard revocationStatus?.isFreshVerifiedGood(for: identity.certificateDER) == true else {
            throw StoreError.preconditionFailed(
                "a fresh, verified OCSP good response is required for this signing identity")
        }
        try validateTeam(identity: identity, profile: profile, deviceUDID: deviceUDID)
        guard profile.covers(bundleIdentifier: appInfo.bundleIdentifier) else {
            throw StoreError.profileUnavailable(
                ProfileMatcher.mismatchExplanation(
                    for: appInfo.bundleIdentifier,
                    among: [profile]))
        }

        for appExtension in appInfo.extensions {
            guard BundleIdentifierPolicy.isValid(appExtension.bundleIdentifier) else {
                throw StoreError.profileUnavailable(
                    "nested app bundle has an invalid bundle identifier: \(appExtension.bundleIdentifier)")
            }
            let matches = ProfileMatcher.preferredMatches(
                for: appExtension.bundleIdentifier,
                among: extensionProfiles)
            guard !matches.isEmpty else {
                throw StoreError.profileUnavailable(
                    ProfileMatcher.mismatchExplanation(
                        for: appExtension.bundleIdentifier,
                        among: extensionProfiles))
            }
            let extensionProfile = try Self.assignedProfile(
                for: appExtension.bundleIdentifier,
                among: extensionProfiles,
                selectedUUID: profileAssignments[appExtension.bundleIdentifier])
            try validateTeam(
                identity: identity, profile: extensionProfile,
                deviceUDID: deviceUDID)
        }
    }

    /// Resolves a nested bundle only from its explicit, reviewed UUID. Unlike
    /// the general matching helper below, this production signing path never
    /// falls back to a lone candidate or to the main app profile.
    static func assignedProfile(
        for bundleIdentifier: String,
        among extensionProfiles: [ProvisioningProfile],
        selectedUUID: String?
    ) throws -> ProvisioningProfile {
        guard let selectedUUID, !selectedUUID.isEmpty else {
            throw StoreError.profileUnavailable(
                "no provisioning profile UUID is assigned to nested bundle "
                    + bundleIdentifier)
        }
        let matches = ProfileMatcher.preferredMatches(
            for: bundleIdentifier, among: extensionProfiles)
        let selected = matches.filter { $0.uuid == selectedUUID }
        guard selected.count == 1, let profile = selected.first else {
            throw StoreError.profileUnavailable(
                "the assigned profile UUID does not uniquely identify a current, covering profile for bundle "
                    + bundleIdentifier)
        }
        return profile
    }

    static func profile(
        for bundleIdentifier: String,
        isMainBundle: Bool,
        mainProfile: ProvisioningProfile,
        extensionProfiles: [ProvisioningProfile],
        selectedUUID: String? = nil
    ) throws -> ProvisioningProfile {
        if isMainBundle { return mainProfile }
        let matches = ProfileMatcher.preferredMatches(
            for: bundleIdentifier, among: extensionProfiles)
        guard !matches.isEmpty else {
            throw StoreError.profileUnavailable(
                ProfileMatcher.mismatchExplanation(
                    for: bundleIdentifier,
                    among: extensionProfiles))
        }
        if let selectedUUID {
            return try assignedProfile(
                for: bundleIdentifier,
                among: extensionProfiles,
                selectedUUID: selectedUUID)
        }
        guard matches.count == 1, let profile = matches.first else {
            throw StoreError.profileUnavailable(
                "multiple preferred profiles cover bundle " + bundleIdentifier)
        }
        return profile
    }

    static func validateTeam(
        identity: PKCS12Identity,
        profile: ProvisioningProfile,
        deviceUDID: String?
    ) throws {
        guard profile.isValid() else {
            throw StoreError.profileUnavailable(
                "the provisioning profile is expired, not yet valid, or has an unverified signature")
        }
        guard identity.isValid() else {
            throw StoreError.profileUnavailable(
                "the signing certificate is outside its validity period or lacks validity dates")
        }
        guard profile.developerCertificates.contains(identity.certificateDER) else {
            throw StoreError.profileUnavailable(
                "the profile does not authorize this exact developer certificate")
        }
        guard profile.isEligible(forDeviceUDID: deviceUDID) else {
            throw StoreError.profileUnavailable(
                "the provisioning profile does not include the selected device UDID")
        }
        guard let identityTeam = identity.teamIdentifier, !identityTeam.isEmpty else {
            throw StoreError.profileUnavailable("the signing certificate has no team identifier")
        }
        guard teamMatches(identityTeam: identityTeam, profile: profile) else {
            throw StoreError.profileUnavailable(
                "the profile team does not match the signing certificate team")
        }
    }

    /// Pure team-binding policy so provisioning regressions can be tested
    /// without manufacturing a platform private-key handle.
    static func teamMatches(
        identityTeam: String,
        profile: ProvisioningProfile
    ) -> Bool {
        profile.matches(teamIdentifier: identityTeam)
    }
}
