//
//  SigningPreparationDiagnostics.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import KagiStoreKit

/// Non-authorizing local profile comparison for one package bundle target.
struct SigningProfileCandidateAssessment: Identifiable, Sendable {
    let uuid: String
    let name: String
    let coversTarget: Bool
    let isSelectable: Bool
    let findings: [String]

    var id: String { uuid }
}

enum SigningPreparationDiagnostics {
    static func matchesInspectedBytes(expectedSHA256: String, actualSHA256: String) -> Bool {
        expectedSHA256.caseInsensitiveCompare(actualSHA256) == .orderedSame
    }

    /// True only when every requested target has a non-empty, explicit user
    /// assignment. This is a UI prerequisite, never a signing authorization.
    static func hasExplicitAssignments(
        for bundleIdentifiers: [String],
        assignments: [String: String]
    ) -> Bool {
        !bundleIdentifiers.isEmpty && bundleIdentifiers.allSatisfy { identifier in
            guard let uuid = assignments[identifier] else { return false }
            return !uuid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    /// Reports every imported profile's current relationship to a target and
    /// signer. A selectable candidate still requires strict pipeline checks,
    /// including fresh OCSP and target-device eligibility.
    static func assessProfiles(
        for bundleIdentifier: String,
        profiles: [ProvisioningProfile],
        identityTeam: String?,
        identityCertificateDER: Data?,
        now: Date = Date()
    ) -> [SigningProfileCandidateAssessment] {
        profiles.map { profile in
            let covers = profile.covers(bundleIdentifier: bundleIdentifier)
            var findings: [String] = []
            if !covers { findings.append("Does not cover this bundle identifier.") }
            if !profile.signatureVerified { findings.append("CMS/trust is unverified.") }
            if let created = profile.creationDate, created > now {
                findings.append("Profile is not valid yet.")
            }
            if profile.expirationDate <= now { findings.append("Profile is expired.") }
            if identityCertificateDER == nil {
                findings.append("Choose a signing identity to compare certificate authorization.")
            } else if let identityCertificateDER,
                !profile.developerCertificates.contains(identityCertificateDER)
            {
                findings.append("Selected certificate is not authorized by this profile.")
            }
            if let identityTeam, !profile.matches(teamIdentifier: identityTeam) {
                findings.append("Profile Team ID does not match the selected identity.")
            } else if identityTeam == nil {
                findings.append("Identity Team ID is unavailable.")
            }
            let selectable = covers && profile.isValid(now: now)
                && identityCertificateDER.map { certificate in
                    profile.developerCertificates.contains(certificate)
                } == true
                && identityTeam.map { team in
                    profile.matches(teamIdentifier: team)
                } == true
            if selectable {
                findings.append("Advisory candidate only; OCSP freshness and device scope are checked later by signing.")
            }
            return SigningProfileCandidateAssessment(
                uuid: profile.uuid, name: profile.name,
                coversTarget: covers, isSelectable: selectable,
                findings: findings)
        }
        .sorted { lhs, rhs in
            if lhs.isSelectable != rhs.isSelectable { return lhs.isSelectable }
            if lhs.coversTarget != rhs.coversTarget { return lhs.coversTarget }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    static func selectableProfiles(
        for bundleIdentifier: String,
        profiles: [ProvisioningProfile],
        identityTeam: String?,
        identityCertificateDER: Data?,
        now: Date = Date()
    ) -> [ProvisioningProfile] {
        guard let identityTeam, let identityCertificateDER else { return [] }
        let eligible = profiles.filter {
            $0.isValid(now: now)
                && $0.developerCertificates.contains(identityCertificateDER)
                && $0.matches(teamIdentifier: identityTeam)
        }
        return ProfileMatcher.preferredMatches(
            for: bundleIdentifier, among: eligible)
    }
}

/// Immutable context handed from Library diagnostics into the contextual
/// Signing Studio route. The same URL and inspected digest are retained.
struct SigningStudioPackageContext {
    let packageURL: URL
    let report: IPAInspectionReport
    let sourceOrigin: LibraryEntry.Origin
    let sourceProvenance: LibraryEntry.SourceProvenance? = nil

    var packageDigest: String { report.packageSHA256 }
}

enum SigningStudioRequestBuilder {
    static func makeRequest(
        context: SigningStudioPackageContext,
        identityReference: String?,
        profileAssignments: [String: String],
        channel: InstallRequest.Channel,
        workspaceDirectory: URL,
        deviceUDID: String?,
        edits: PackageEditOptions?,
        injections: [URL],
        injectionOptions: InjectionOptions,
        appGroups: Set<String>?,
        entitlementOverrides: [String: Any]
    ) -> InstallRequest {
        InstallRequest(
            source: .local(context.packageURL),
            channel: channel,
            identityReference: identityReference,
            workspaceDirectory: workspaceDirectory,
            deviceUDID: deviceUDID,
            edits: edits,
            injections: injections,
            injectionOptions: injectionOptions,
            appGroups: appGroups,
            entitlementOverrides: entitlementOverrides,
            displayNameOverride: context.report.displayName,
            profileAssignments: profileAssignments,
            expectedSourceSHA256: context.packageDigest)
    }
}
