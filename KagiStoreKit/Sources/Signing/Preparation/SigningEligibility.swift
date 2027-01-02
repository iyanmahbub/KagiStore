//
//  SigningEligibility.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Preflight policy shared by signing backends. Profiles are authorization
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
        profileAssignments: [String: String] = [:],
        edits: PackageEditOptions? = nil,
        requestedEntitlements: [String: Any] = [:],
        increaseMemoryLimit: Bool = false,
        appGroups: Set<String>? = nil
    ) throws {
        let targets = Self.targets(appInfo: appInfo, edits: edits)
        guard let mainIdentifier = targets.first, BundleIdentifierPolicy.isValid(mainIdentifier) else {
            throw StoreError.profileUnavailable("the main app has an invalid bundle identifier")
        }
        guard Set(targets).count == targets.count else {
            throw StoreError.profileUnavailable("the edited app and nested bundle identifiers are not unique")
        }
        if let selectedUUID = profileAssignments[mainIdentifier], selectedUUID != profile.uuid {
            throw StoreError.profileUnavailable("the assigned main profile UUID does not match the selected profile")
        }
        let unexpectedAssignments = Set(profileAssignments.keys).subtracting(targets)
        guard unexpectedAssignments.isEmpty else {
            throw StoreError.profileUnavailable(
                "profile assignments do not match the retained package targets: "
                    + unexpectedAssignments.sorted().joined(separator: ", "))
        }
        guard profile.isValid() else { throw StoreError.profileExpired }
        // The certificate is examined before the profile is trusted: an identity whose key
        // was never proved to match its certificate cannot produce a verifiable signature,
        // whatever the profile says about it.
        try Self.certificateGate(evidence: CertificateProvider.Evidence(identity: identity))
        guard revocationStatus?.isFreshVerifiedGood(for: identity.certificateDER) == true else {
            throw StoreError.preconditionFailed(
                "a fresh, verified OCSP good response is required for this signing identity")
        }
        try validateTeam(identity: identity, profile: profile, deviceUDID: deviceUDID)
        guard profile.covers(bundleIdentifier: mainIdentifier) else {
            throw StoreError.profileUnavailable(
                ProfileMatcher.mismatchExplanation(
                    for: mainIdentifier,
                    among: [profile]))
        }
        try validateEntitlements(
            profile: profile, bundleIdentifier: mainIdentifier,
            requested: requestedEntitlements, increaseMemoryLimit: increaseMemoryLimit,
            appGroups: appGroups)
        try Self.profileGate(
            profile: profile, bundleIdentifier: mainIdentifier,
            teamIdentifier: identity.teamIdentifier,
            certificateDER: identity.certificateDER, deviceUDID: deviceUDID)

        for identifier in targets.dropFirst() {
            guard BundleIdentifierPolicy.isValid(identifier) else {
                throw StoreError.profileUnavailable(
                    "nested app bundle has an invalid bundle identifier: \(identifier)")
            }
            let matches = extensionProfiles.filter { $0.isValid() && $0.covers(bundleIdentifier: identifier) }
            guard !matches.isEmpty else {
                throw StoreError.profileUnavailable(
                    ProfileMatcher.mismatchExplanation(for: identifier, among: extensionProfiles))
            }
            let extensionProfile = try Self.assignedProfile(
                for: identifier,
                among: extensionProfiles,
                selectedUUID: profileAssignments[identifier],
                excludingUUID: profile.uuid)
            try validateTeam(
                identity: identity, profile: extensionProfile,
                deviceUDID: deviceUDID)
            try validateEntitlements(
                profile: extensionProfile, bundleIdentifier: identifier,
                requested: requestedEntitlements, increaseMemoryLimit: increaseMemoryLimit,
                appGroups: appGroups)
            // Nested bundles are authorized independently: a profile that covers the
            // extension is not thereby a profile that may sign it.
            try Self.profileGate(
                profile: extensionProfile, bundleIdentifier: identifier,
                teamIdentifier: identity.teamIdentifier,
                certificateDER: identity.certificateDER, deviceUDID: deviceUDID)
        }
    }

    // MARK: - Shared gates

    /// Refuses a certificate that cannot sign, with every reason it cannot.
    static func certificateGate(
        evidence: CertificateProvider.Evidence, now: Date = Date()
    ) throws {
        let assessment = CertificateProvider.assess(evidence, now: now)
        guard assessment.isUsable else {
            throw StoreError.profileUnavailable(assessment.summary)
        }
    }

    /// Refuses a profile whose own contents do not authorize this signature.
    ///
    /// `requiredForInstall` stays false on this path because signing is also used for
    /// export and OTA handoff, where an App Store profile is a legitimate choice; the
    /// install path passes `true` so a distribution profile is refused there.
    static func profileGate(
        profile: ProvisioningProfile,
        bundleIdentifier: String,
        teamIdentifier: String?,
        certificateDER: Data?,
        deviceUDID: String?,
        requiredForInstall: Bool = false,
        now: Date = Date()
    ) throws {
        let report = ProfileValidator.validate(
            profile,
            bundleIdentifier: bundleIdentifier,
            teamIdentifier: teamIdentifier,
            certificateDER: certificateDER,
            deviceUDID: deviceUDID,
            requiredForInstall: requiredForInstall,
            now: now)
        guard report.isUsable else {
            throw StoreError.profileUnavailable(report.summary)
        }
    }

    private static func validateEntitlements(
        profile: ProvisioningProfile, bundleIdentifier: String,
        requested: [String: Any], increaseMemoryLimit: Bool, appGroups: Set<String>?
    ) throws {
        do {
            _ = try EntitlementsPolicy.resolve(
                profile: profile, bundleIdentifier: bundleIdentifier,
                requested: requested, increaseMemoryLimit: increaseMemoryLimit,
                appGroups: appGroups)
        } catch {
            throw StoreError.signingFailed(
                "Entitlement authorization for \(bundleIdentifier) failed: \(error.localizedDescription)")
        }
    }

    static func targets(appInfo: AppBundleInfo, edits: PackageEditOptions?) -> [String] {
        (edits ?? PackageEditOptions()).signingTargetIdentifiers(
            mainBundleIdentifier: appInfo.bundleIdentifier,
            nestedBundleIdentifiers: appInfo.extensions.map(\.bundleIdentifier),
            nestedBundlePaths: Dictionary(
                appInfo.extensions.compactMap { item in
                    item.relativePath.map { (item.bundleIdentifier, $0) }
                }, uniquingKeysWith: { first, _ in first }))
    }

    static func validateEditedTargets(
        appInfo: AppBundleInfo, edits: PackageEditOptions?, signedIdentifier: String,
        nestedIdentifiers: [String]
    ) throws {
        let planned = targets(appInfo: appInfo, edits: edits)
        guard planned == [signedIdentifier] + nestedIdentifiers.sorted() else {
            throw StoreError.signingFailed(
                "The edited bundle targets differ from signing preflight; reopen package preparation.")
        }
    }

    /// Resolves a nested bundle only from its explicit, reviewed UUID. Unlike
    /// the general matching helper below, this production signing path never
    /// falls back to a lone candidate or to the main app profile.
    static func assignedProfile(
        for bundleIdentifier: String,
        among extensionProfiles: [ProvisioningProfile],
        selectedUUID: String?,
        excludingUUID: String? = nil
    ) throws -> ProvisioningProfile {
        guard let selectedUUID, !selectedUUID.isEmpty else {
            throw StoreError.profileUnavailable(
                "no provisioning profile UUID is assigned to nested bundle "
                    + bundleIdentifier)
        }
        guard selectedUUID != excludingUUID else {
            throw StoreError.profileUnavailable(
                "nested bundle \(bundleIdentifier) requires a profile distinct from the main app")
        }
        // An explicit UUID may select a valid wildcard when an exact profile
        // for another identity exists; identity/team are checked separately.
        let selected = extensionProfiles.filter { $0.uuid == selectedUUID }
        guard selected.count == 1, let profile = selected.first,
            profile.isValid(), profile.covers(bundleIdentifier: bundleIdentifier)
        else {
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
                selectedUUID: selectedUUID,
                excludingUUID: mainProfile.uuid)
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
