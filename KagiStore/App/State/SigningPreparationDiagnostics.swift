//
//  SigningPreparationDiagnostics.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import KagiStoreKit

/// Severity is advisory UI state only; signing authorization remains in the kit pipeline.
enum SigningDiagnosticSeverity: String, Equatable, Sendable {
    case blocking
    case warning
}

/// Diagnostic vocabulary shared by preparation surfaces. `ready` describes
/// only the scoped local check; a package is never shown as signed until the
/// staged output has passed every configured verifier. `notChecked` is the
/// initial state for stages that have not run.
enum SigningDiagnosticState: String, Sendable {
    case ready
    case blocked
    case warning
    case unknown
    case notChecked

    var title: String {
        switch self {
        case .ready: "Ready"
        case .blocked: "Blocked"
        case .warning: "Warning"
        case .unknown: "Unknown"
        case .notChecked: "Not Checked"
        }
    }
}

struct SigningDiagnosticFinding: Identifiable, Sendable {
    let severity: SigningDiagnosticSeverity
    let message: String
    let recovery: String

    var id: String { "\(severity.rawValue):\(message)" }
}

struct SigningIdentityDiagnosticInput: Sendable {
    let stableReference: String
    let label: String
    let teamIdentifier: String?
    let notBefore: Date?
    let notAfter: Date?
    let keyStatus: PKCS12Identity.SigningKeyStatus
    let certificateKeyMatchVerified: Bool
}

struct SigningIdentityAssessment: Identifiable, Sendable {
    let input: SigningIdentityDiagnosticInput
    let findings: [SigningDiagnosticFinding]

    var id: String { input.stableReference }
    var isUsable: Bool { !findings.contains { $0.severity == .blocking } }
    var state: SigningDiagnosticState {
        if blockers.isEmpty { return warnings.isEmpty ? .ready : .warning }
        return .blocked
    }
    var blockers: [SigningDiagnosticFinding] {
        findings.filter { $0.severity == .blocking }
    }
    var warnings: [SigningDiagnosticFinding] {
        findings.filter { $0.severity == .warning }
    }
}

/// Non-authorizing local profile comparison for one exact package bundle target.
struct SigningProfileCandidateAssessment: Identifiable, Sendable {
    let candidateIndex: Int
    let uuid: String
    let name: String
    let bundleIdentifier: String
    let coversTarget: Bool
    let isSelectable: Bool
    let blockers: [SigningDiagnosticFinding]
    let warnings: [SigningDiagnosticFinding]

    var id: String { "\(uuid):\(candidateIndex)" }
    /// Even a selectable profile remains a warning until fresh revocation
    /// checks and the actual signing/output-verification pipeline complete.
    var state: SigningDiagnosticState {
        if !blockers.isEmpty { return .blocked }
        if !coversTarget { return .blocked }
        if !isSelectable { return .unknown }
        return .warning
    }
    var findings: [String] { (blockers + warnings).map(\.message) }
}

enum SigningPreparationDiagnostics {
    private static let soonExpiryWindow: TimeInterval = 14 * 24 * 60 * 60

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
            guard BundleIdentifierPolicy.isValid(identifier),
                let uuid = assignments[identifier] else { return false }
            return !uuid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    static func identityInputs(_ identities: [PKCS12Identity]) -> [SigningIdentityDiagnosticInput] {
        identities.map { identity in
            SigningIdentityDiagnosticInput(
                stableReference: identity.stableReference,
                label: identity.label,
                teamIdentifier: identity.teamIdentifier,
                notBefore: identity.notBefore,
                notAfter: identity.notAfter,
                keyStatus: identity.signingKeyStatus,
                certificateKeyMatchVerified: identity.certificateKeyMatchVerified)
        }
    }

    static func assessIdentities(
        _ identities: [SigningIdentityDiagnosticInput],
        now: Date = Date()
    ) -> [SigningIdentityAssessment] {
        let referenceCounts = Dictionary(grouping: identities, by: \.stableReference)
        let labelGroups = Dictionary(grouping: identities) {
            $0.label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
        return identities.map { identity in
            var findings: [SigningDiagnosticFinding] = []
            func block(_ message: String, recovery: String) {
                findings.append(.init(severity: .blocking, message: message, recovery: recovery))
            }
            func warn(_ message: String, recovery: String) {
                findings.append(.init(severity: .warning, message: message, recovery: recovery))
            }

            if identity.certificateKeyMatchVerified {
                // The association is verified from key material, never from the label or bag ID.
            } else {
                block("The private key has not been cryptographically matched to this certificate.",
                    recovery: "Re-import a PKCS#12 export containing this certificate and its matching private key.")
            }
            if let notBefore = identity.notBefore, let notAfter = identity.notAfter,
                notBefore < notAfter
            {
                if notBefore > now {
                    block("The certificate is not valid until \(notBefore.formatted(date: .abbreviated, time: .shortened)).",
                        recovery: "Wait until the certificate becomes valid or import a currently valid identity.")
                }
                if notAfter <= now {
                    block("The certificate expired on \(notAfter.formatted(date: .abbreviated, time: .omitted)).",
                        recovery: "Renew the developer certificate and import its replacement identity.")
                } else if notAfter.timeIntervalSince(now) <= soonExpiryWindow {
                    warn("The certificate expires \(notAfter.formatted(date: .abbreviated, time: .omitted)).",
                        recovery: "Plan to renew it and refresh affected provisioning profiles before expiry.")
                }
            } else {
                block("The certificate validity period is missing or malformed.",
                    recovery: "Re-export or replace this certificate with a complete X.509 identity.")
            }
            if identity.teamIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
                block("The certificate has no usable Team ID.",
                    recovery: "Import a developer signing certificate issued to the intended Apple team.")
            }
            appendKeyFinding(identity.keyStatus, block: block)
            if (referenceCounts[identity.stableReference]?.count ?? 0) > 1 {
                block("The same certificate identity is stored more than once.",
                    recovery: "Remove duplicate imports and keep one certificate entry.")
            }
            if let group = labelGroups[identity.label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()],
                Set(group.map(\.stableReference)).count > 1
            {
                warn("More than one distinct certificate is displayed as ‘\(identity.label)’; selection must use its SHA-256 identity.",
                    recovery: "Compare the certificate fingerprints and select the intended Team ID explicitly.")
            }
            return SigningIdentityAssessment(input: identity, findings: findings)
        }
    }

    private static func appendKeyFinding(
        _ status: PKCS12Identity.SigningKeyStatus,
        block: (String, String) -> Void
    ) {
        switch status {
        case .available:
            break
        case .unavailable:
            block("No usable private signing key is available for this certificate.",
                "Re-import the PKCS#12 file with its private key and verify the device Keychain can unlock it.")
        case .unsupported:
            block("The private-key type or signing algorithm is unsupported by KagiStore.",
                "Use a supported RSA or ECDSA developer identity, then import it again.")
        }
    }

    /// Reports profile trust, validity, exact App ID/team/certificate binding,
    /// device scope and requested-entitlement compatibility for one bundle.
    /// Unverified profile claims are never used to assess entitlement grants.
    static func assessProfiles(
        for bundleIdentifier: String,
        profiles: [ProvisioningProfile],
        identityTeam: String?,
        identityCertificateDER: Data?,
        identityIsUsable: Bool? = nil,
        deviceUDID: String? = nil,
        requestedEntitlements: [String: Any] = [:],
        selectedAppGroups: Set<String>? = nil,
        now: Date = Date()
    ) -> [SigningProfileCandidateAssessment] {
        let profileCounts = Dictionary(grouping: profiles, by: \.uuid).mapValues(\.count)
        return profiles.enumerated().map { candidateIndex, profile in
            var blockers: [SigningDiagnosticFinding] = []
            var warnings: [SigningDiagnosticFinding] = []
            func block(_ message: String, recovery: String) {
                blockers.append(.init(severity: .blocking, message: message, recovery: recovery))
            }
            func warn(_ message: String, recovery: String) {
                warnings.append(.init(severity: .warning, message: message, recovery: recovery))
            }

            if !BundleIdentifierPolicy.isValid(bundleIdentifier) {
                block("The edited bundle identifier ‘\(bundleIdentifier)’ is invalid.",
                    recovery: "Use a valid reverse-DNS bundle identifier without empty labels or wildcards.")
            }
            if (profileCounts[profile.uuid] ?? 0) > 1 {
                block("More than one imported profile uses UUID ‘\(profile.uuid)’; profile assignment is ambiguous.",
                    recovery: "Remove duplicate or conflicting imports, then select one unambiguous profile.")
            }

            let trusted = profile.signatureVerified
            let covers = trusted && profile.covers(bundleIdentifier: bundleIdentifier)
            if !trusted {
                block("Profile ‘\(profile.name)’ has no verified CMS signature and trusted Apple chain.",
                    recovery: "Obtain the original .mobileprovision from Apple and import it again; its plist contents cannot authorize signing.")
                warn("The profile payload is untrusted. Its dates, App ID, team, device list, certificate list and entitlement claims were not used for compatibility decisions.",
                    recovery: "Use only a profile whose CMS signature and Apple trust chain verify successfully.")
            } else {
                if let created = profile.creationDate {
                    if created > now {
                        block("Profile ‘\(profile.name)’ is not valid until \(created.formatted(date: .abbreviated, time: .shortened)).",
                            recovery: "Use a profile that is currently active.")
                    }
                } else {
                    warn("Profile ‘\(profile.name)’ has no readable creation date, so its start of validity cannot be confirmed locally.",
                        recovery: "Re-download the original profile from Apple; signing still requires authoritative pipeline validation.")
                }
                if profile.expirationDate <= now {
                    block("Profile ‘\(profile.name)’ expired on \(profile.expirationDate.formatted(date: .abbreviated, time: .omitted)).",
                        recovery: "Refresh or re-download the profile from Apple.")
                } else if profile.expirationDate.timeIntervalSince(now) <= soonExpiryWindow {
                    warn("Profile ‘\(profile.name)’ expires \(profile.expirationDate.formatted(date: .abbreviated, time: .omitted)).",
                        recovery: "Refresh it before expiry so future signing remains available.")
                }
                if !covers {
                    block("Profile ‘\(profile.name)’ authenticated App ID ‘\(profile.applicationIdentifier ?? "<missing>")’ does not cover bundle ‘\(bundleIdentifier)’.",
                        recovery: "Choose a profile whose authenticated application-identifier covers this exact app or extension bundle.")
                }
                if identityCertificateDER == nil {
                    warn("Choose a signing identity to check certificate membership in profile ‘\(profile.name)’.",
                        recovery: "Select or import the intended signing certificate.")
                } else if let identityCertificateDER,
                    !profile.developerCertificates.contains(identityCertificateDER)
                {
                    block("Profile ‘\(profile.name)’ does not authorize the selected certificate for bundle ‘\(bundleIdentifier)’.",
                        recovery: "Use a profile that lists this exact certificate, or explicitly select a different compatible identity.")
                }
                if identityTeam == nil || identityTeam?.isEmpty == true {
                    warn("The selected identity has no available Team ID to compare with profile ‘\(profile.name)’.",
                        recovery: "Import a developer certificate with a readable Team ID.")
                } else if let identityTeam, !profile.matches(teamIdentifier: identityTeam) {
                    block("Profile ‘\(profile.name)’ Team ID does not match selected identity team ‘\(identityTeam)’.",
                        recovery: "Choose a profile and certificate issued for the same Apple team.")
                }
                if identityIsUsable == false {
                    block("The selected signing identity is expired, lacks a signing key, or has another identity error.",
                        recovery: "Resolve the certificate findings above before assigning a profile.")
                }
                if profile.provisionsAllDevices {
                    // Authenticated all-device profiles need no specific device entry.
                } else if let deviceUDID, !deviceUDID.isEmpty {
                    if !profile.isEligible(forDeviceUDID: deviceUDID) {
                        block("Profile ‘\(profile.name)’ does not provision the selected device (UDID ending \(deviceUDID.suffix(6))).",
                            recovery: "Register this device with the team and refresh the profile, or explicitly choose a profile that includes it.")
                    }
                } else {
                    block("Device eligibility for profile ‘\(profile.name)’ cannot be established because no target UDID is available.",
                        recovery: "Connect/select the target device so KagiStore can compare its exact UDID, or use an authenticated all-device profile.")
                }

                // Profile entitlement claims become comparison input only after
                // the CMS signer chain and profile time window are established.
                if profile.isValid(now: now), covers {
                    let derivedKeys: Set<String> = [
                        "application-identifier", "com.apple.application-identifier",
                        "team-identifier", "com.apple.developer.team-identifier",
                    ]
                    let ungranted = requestedEntitlements.keys.filter {
                        !derivedKeys.contains($0) && profile.entitlements[$0] == nil
                    }.sorted()
                    if !ungranted.isEmpty {
                        block("Profile ‘\(profile.name)’ does not grant requested entitlement(s) for bundle ‘\(bundleIdentifier)’: \(ungranted.joined(separator: ", ")); signing will fail closed.",
                            recovery: "Remove the unsupported requests or use a profile that grants those capabilities.")
                    }
                    if let selectedAppGroups, !selectedAppGroups.isEmpty {
                        let ungrantedGroups = selectedAppGroups.filter {
                            !EntitlementsPolicy.grantsAppGroup($0, in: profile)
                        }.sorted()
                        if !ungrantedGroups.isEmpty {
                            block("Profile ‘\(profile.name)’ does not grant selected app group(s) for bundle ‘\(bundleIdentifier)’: \(ungrantedGroups.joined(separator: ", ")); signing will fail closed.",
                                recovery: "Remove those group selections or choose a profile that grants them.")
                        }
                    }
                    do {
                        _ = try EntitlementsPolicy.resolve(
                            profile: profile,
                            bundleIdentifier: bundleIdentifier,
                            requested: requestedEntitlements,
                            appGroups: selectedAppGroups)
                    } catch {
                        block("Entitlement compatibility failed for profile ‘\(profile.name)’ and bundle ‘\(bundleIdentifier)’: \(error.localizedDescription)",
                            recovery: "Edit the named entitlement request or choose a profile that explicitly grants its requested value.")
                    }
                }
            }

            if identityIsUsable == nil {
                warn("The selected identity has not passed local usability checks, so this profile cannot be selected yet.",
                    recovery: "Review the identity's certificate dates, private key, Team ID and certificate/key association first.")
            }
            let identityKnown = identityCertificateDER != nil
                && identityTeam?.isEmpty == false
                && identityIsUsable == true
            let selectable = blockers.isEmpty && identityKnown
            if selectable {
                warn("Local eligibility passed for this target, but fresh OCSP and strict signing-pipeline verification are still required.",
                    recovery: "Resolve any later preflight finding; this comparison is not signing authorization.")
            }
            return SigningProfileCandidateAssessment(
                candidateIndex: candidateIndex,
                uuid: profile.uuid,
                name: profile.name,
                bundleIdentifier: bundleIdentifier,
                coversTarget: covers,
                isSelectable: selectable,
                blockers: blockers,
                warnings: warnings)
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
        identityIsUsable: Bool? = nil,
        deviceUDID: String? = nil,
        requestedEntitlements: [String: Any] = [:],
        selectedAppGroups: Set<String>? = nil,
        excludingProfileUUIDs: Set<String> = [],
        now: Date = Date()
    ) -> [ProvisioningProfile] {
        let assessed = assessProfiles(
            for: bundleIdentifier,
            profiles: profiles,
            identityTeam: identityTeam,
            identityCertificateDER: identityCertificateDER,
            identityIsUsable: identityIsUsable,
            deviceUDID: deviceUDID,
            requestedEntitlements: requestedEntitlements,
            selectedAppGroups: selectedAppGroups,
            now: now)
        let eligibleIndices = Set(assessed.filter(\.isSelectable).map(\.candidateIndex))
        let eligible = profiles.enumerated().compactMap { index, profile in
            eligibleIndices.contains(index) && !excludingProfileUUIDs.contains(profile.uuid)
                ? profile : nil
        }
        // Explicit assignments may select any covering profile; exact matches
        // are shown first without hiding a valid wildcard the user chose.
        let exact = Set(ProfileMatcher.preferredMatches(for: bundleIdentifier, among: eligible)
            .filter { $0.applicationIdentifier == "\($0.applicationIdentifierPrefix ?? "").\(bundleIdentifier)" }
            .map(\.uuid))
        return eligible.sorted { lhs, rhs in
            let lhsExact = exact.contains(lhs.uuid)
            let rhsExact = exact.contains(rhs.uuid)
            if lhsExact != rhsExact { return lhsExact }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }
}

enum SigningReadinessCode: String, Equatable, Sendable {
    case missingIdentity
    case invalidIdentity
    case missingProfile
    case invalidOrUnverifiedProfile
    case teamIdentifierMismatch
    case bundleIdentifierMismatch
    case nestedProfileAssignmentFailure
    case unauthorizedEntitlement
    case unsupportedArchitecture
    case unsupportedBundleLayout
    case invalidMachOStructure
    case insufficientSigningCapability
    case packageIntegrityFailure
    case signingCancelled
    case finalVerificationFailure
    case ready
}

enum SigningReadinessDestination: Equatable, Sendable {
    case certificates
    case signingSettings
    case packageOptions
}

struct SigningReadinessFinding: Identifiable, Sendable {
    let code: SigningReadinessCode
    let severity: SigningDiagnosticSeverity
    let context: String
    let message: String
    let recovery: String
    let destination: SigningReadinessDestination?

    var id: String { "\(code.rawValue):\(context):\(message)" }
}

enum SigningReadinessDiagnostics {
    static func missingAssignment(context: String, nested: Bool) -> SigningReadinessFinding {
        SigningReadinessFinding(
            code: nested ? .nestedProfileAssignmentFailure : .missingProfile,
            severity: .blocking,
            context: context,
            message: "No explicit profile is assigned to this bundle.",
            recovery: "Choose a verified profile specifically for this bundle identifier.",
            destination: .certificates)
    }

    static func profileFailure(
        context: String,
        message: String,
        recovery: String,
        nested: Bool
    ) -> SigningReadinessFinding {
        let normalized = message.lowercased()
        let code: SigningReadinessCode
        if normalized.contains("entitlement") || normalized.contains("grant") {
            code = .unauthorizedEntitlement
        } else if normalized.contains("team") {
            code = .teamIdentifierMismatch
        } else if normalized.contains("certificate") && normalized.contains("not authorize") {
            code = .invalidOrUnverifiedProfile
        } else if normalized.contains("bundle") || normalized.contains("app id") {
            code = .bundleIdentifierMismatch
        } else if normalized.contains("verified cms") || normalized.contains("signature")
            || normalized.contains("expired") || normalized.contains("not valid")
        {
            code = .invalidOrUnverifiedProfile
        } else {
            code = nested ? .nestedProfileAssignmentFailure : .invalidOrUnverifiedProfile
        }
        return SigningReadinessFinding(
            code: code,
            severity: .blocking,
            context: context,
            message: message,
            recovery: recovery,
            destination: code == .unauthorizedEntitlement ? .packageOptions : .certificates)
    }

    static func signingCancelled(context: String, recovery: String) -> SigningReadinessFinding {
        SigningReadinessFinding(
            code: .signingCancelled,
            severity: .warning,
            context: context,
            message: "Signing was cancelled before a verified result was reported.",
            recovery: recovery,
            destination: nil)
    }

    static func finalVerificationFailure(
        context: String,
        message: String,
        recovery: String
    ) -> SigningReadinessFinding {
        SigningReadinessFinding(
            code: .finalVerificationFailure,
            severity: .blocking,
            context: context,
            message: message,
            recovery: recovery,
            destination: nil)
    }
}

/// Immutable context handed from Library diagnostics into the contextual
/// Signing Studio route. The same URL, inspected digest, and full-member
/// integrity assessment are retained; the assessment is still not signing authorization.
struct SigningStudioPackageContext {
    let packageURL: URL
    let report: IPAInspectionReport
    let integrity: IPAPackageIntegrityValidator.Result
    let sourceOrigin: LibraryEntry.Origin
    var sourceProvenance: LibraryEntry.SourceProvenance? = nil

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
            entitlementOverrides: entitlementOverrides,
            workspaceDirectory: workspaceDirectory,
            deviceUDID: deviceUDID,
            edits: edits,
            injections: injections,
            injectionOptions: injectionOptions,
            appGroups: appGroups,
            displayNameOverride: context.report.displayName,
            profileAssignments: profileAssignments,
            expectedSourceSHA256: context.packageDigest)
    }
}
