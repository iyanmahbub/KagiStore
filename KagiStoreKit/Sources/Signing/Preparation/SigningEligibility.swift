//
//  SigningEligibility.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Preflight policy shared by signing engines. Profiles are authorization
/// artifacts: their CMS trust, bundle scope, and team must agree with the
/// imported signing identity before any bundle is modified.
enum SigningEligibility {
    static func validate(
        identity: PKCS12Identity,
        profile: ProvisioningProfile,
        revocationStatus: RevocationStatus?,
        appInfo: AppBundleInfo,
        extensionProfiles: [ProvisioningProfile],
        deviceUDID: String?
    ) throws {
        guard profile.isValid() else { throw StoreError.profileExpired }
        guard revocationStatus?.isFreshVerifiedGood(for: identity.certificateDER) == true else {
            throw StoreError.preconditionFailed(
                "a fresh, verified OCSP good response is required for this signing identity")
        }
        try validateTeam(identity: identity, profile: profile, deviceUDID: deviceUDID)
        guard profile.covers(bundleIdentifier: appInfo.bundleIdentifier) else {
            throw StoreError.profileUnavailable("the main profile does not cover the app identifier")
        }

        for appExtension in appInfo.extensions {
            let matches = ProfileMatcher.preferredMatches(
                for: appExtension.bundleIdentifier,
                among: extensionProfiles)
            guard !matches.isEmpty else {
                throw StoreError.profileUnavailable(
                    "no valid profile covers extension " + appExtension.bundleIdentifier)
            }
            guard matches.count == 1, let extensionProfile = matches.first else {
                throw StoreError.profileUnavailable(
                    "multiple preferred profiles cover extension "
                        + appExtension.bundleIdentifier)
            }
            try validateTeam(
                identity: identity, profile: extensionProfile,
                deviceUDID: deviceUDID)
        }
    }

    static func profile(
        for bundleIdentifier: String,
        isMainBundle: Bool,
        mainProfile: ProvisioningProfile,
        extensionProfiles: [ProvisioningProfile]
    ) throws -> ProvisioningProfile {
        if isMainBundle { return mainProfile }
        let matches = ProfileMatcher.preferredMatches(
            for: bundleIdentifier, among: extensionProfiles)
        guard !matches.isEmpty else {
            throw StoreError.profileUnavailable(
                "no valid profile covers bundle " + bundleIdentifier)
        }
        guard matches.count == 1, let profile = matches.first else {
            throw StoreError.profileUnavailable(
                "multiple preferred profiles cover bundle " + bundleIdentifier)
        }
        return profile
    }

    private static func validateTeam(
        identity: PKCS12Identity,
        profile: ProvisioningProfile,
        deviceUDID: String?
    ) throws {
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
        let profileTeams = Set(profile.teamIdentifiers + [profile.teamIdentifierFromEntitlements].compactMap { $0 })
        let entitlementTeam = profile.entitlements["com.apple.developer.team-identifier"] as? String
        return profileTeams.count == 1
            && profileTeams.contains(identityTeam)
            && profile.applicationSeed == identityTeam
            && (entitlementTeam == nil || entitlementTeam == identityTeam)
    }
}
