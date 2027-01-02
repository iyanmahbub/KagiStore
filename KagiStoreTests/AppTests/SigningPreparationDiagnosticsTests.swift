//
//  SigningPreparationDiagnosticsTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStore
@testable import KagiStoreKit

final class SigningPreparationDiagnosticsTests: XCTestCase {
    private let certificate = Data([0x30, 0x03, 0x01, 0x02, 0x03])
    private let bundleIdentifier = "com.example.libraryapp"

    private func profile(
        uuid: String = "PROFILE-1",
        appIdentifier: String = "TEAMID.com.example.libraryapp",
        team: String = "TEAMID",
        certificate: Data? = Data([0x30, 0x03, 0x01, 0x02, 0x03]),
        signatureVerified: Bool = true,
        creation: Date? = nil,
        expiration: Date = Date().addingTimeInterval(86_400),
        provisionedDevices: [String]? = nil,
        provisionsAllDevices: Bool = true,
        extraEntitlements: [String: Any] = [:]
    ) throws -> ProvisioningProfile {
        var entitlements: [String: Any] = [
            "application-identifier": appIdentifier,
            "team-identifier": team,
        ]
        for (key, value) in extraEntitlements { entitlements[key] = value }
        let entitlementData = try PropertyListSerialization.data(
            fromPropertyList: entitlements,
            format: .xml,
            options: 0)
        return ProvisioningProfile(
            name: "Profile \(uuid)",
            uuid: uuid,
            teamName: "Example Team",
            teamIdentifiers: [team],
            applicationIdentifierPrefixes: [team],
            appName: "Example",
            creationDate: creation,
            expirationDate: expiration,
            entitlementsData: entitlementData,
            developerCertificates: certificate.map { [$0] } ?? [],
            provisionedDevices: provisionedDevices,
            provisionsAllDevices: provisionsAllDevices,
            rawData: Data("fixture-\(uuid)".utf8),
            signatureVerified: signatureVerified)
    }

    func testCandidateRequiresBundleCoverageTrustedCurrentProfileAndCertificateTeamMatch() throws {
        let profile = try profile()
        let assessments = SigningPreparationDiagnostics.assessProfiles(
            for: bundleIdentifier,
            profiles: [profile],
            identityTeam: "TEAMID",
            identityCertificateDER: certificate,
            identityIsUsable: true)

        XCTAssertEqual(assessments.map(\.uuid), ["PROFILE-1"])
        XCTAssertTrue(assessments[0].coversTarget)
        XCTAssertTrue(assessments[0].isSelectable)
        XCTAssertEqual(
            assessments[0].state, .warning,
            "local eligibility must not be displayed as end-to-end signing success")
        XCTAssertTrue(
            assessments[0].warnings.contains {
                $0.message.contains("no readable creation date")
            }, "missing profile dates must not be mistaken for confirmed validity")
        XCTAssertTrue(
            assessments[0].findings.contains {
                $0.contains("fresh OCSP")
            }, "candidate status must remain explicitly advisory")
    }

    func testProfileAssessmentRemainsUnknownUntilIdentityIsSelected() throws {
        let assessment = try XCTUnwrap(
            SigningPreparationDiagnostics.assessProfiles(
                for: bundleIdentifier,
                profiles: [profile()],
                identityTeam: nil,
                identityCertificateDER: nil,
                identityIsUsable: nil
            ).first)
        XCTAssertFalse(assessment.isSelectable)
        XCTAssertEqual(assessment.state, .unknown)
    }

    func testUntrustedExpiredAndWrongIdentityProfilesAreNotSelectable() throws {
        let profiles = [
            try profile(uuid: "UNTRUSTED", signatureVerified: false),
            try profile(uuid: "EXPIRED", expiration: Date().addingTimeInterval(-1)),
            try profile(uuid: "WRONG-CERT", certificate: Data([0x01])),
            try profile(
                uuid: "WRONG-TEAM",
                appIdentifier: "OTHERTEAM.com.example.libraryapp",
                team: "OTHERTEAM"),
            try profile(
                uuid: "WRONG-BUNDLE",
                appIdentifier: "TEAMID.com.example.other"),
        ]
        let assessments = SigningPreparationDiagnostics.assessProfiles(
            for: bundleIdentifier,
            profiles: profiles,
            identityTeam: "TEAMID",
            identityCertificateDER: certificate)

        XCTAssertEqual(assessments.count, profiles.count)
        XCTAssertTrue(assessments.allSatisfy { !$0.isSelectable })
        XCTAssertTrue(assessments.contains { $0.state == .blocked })
        XCTAssertTrue(assessments.contains { $0.findings.contains { $0.contains("verified CMS signature") } })
        XCTAssertTrue(assessments.contains { $0.findings.contains { $0.contains("expired") } })
        XCTAssertTrue(assessments.contains { $0.findings.contains { $0.contains("certificate") } })
        XCTAssertTrue(assessments.contains { !$0.coversTarget })
    }

    func testEveryBundleTargetNeedsAnExplicitNonemptyProfileAssignment() {
        let targets = [bundleIdentifier, bundleIdentifier + ".widget"]
        XCTAssertFalse(
            SigningPreparationDiagnostics.hasExplicitAssignments(
                for: targets, assignments: [bundleIdentifier: "PROFILE-MAIN"]))
        XCTAssertFalse(
            SigningPreparationDiagnostics.hasExplicitAssignments(
                for: targets,
                assignments: [
                    bundleIdentifier: "PROFILE-MAIN",
                    bundleIdentifier + ".widget": "  ",
                ]))
        XCTAssertTrue(
            SigningPreparationDiagnostics.hasExplicitAssignments(
                for: targets,
                assignments: [
                    bundleIdentifier: "PROFILE-MAIN",
                    bundleIdentifier + ".widget": "PROFILE-EXT",
                ]))
        XCTAssertFalse(
            SigningPreparationDiagnostics.hasExplicitAssignments(
                for: [], assignments: [:]))
    }

    func testReadinessMapsNestedAssignmentAndEntitlementDenialToActionableStates() {
        let nested = SigningReadinessDiagnostics.missingAssignment(
            context: "Widget · com.example.libraryapp.widget", nested: true)
        XCTAssertEqual(nested.code, .nestedProfileAssignmentFailure)
        XCTAssertEqual(nested.severity, .blocking)
        XCTAssertEqual(nested.destination, .certificates)
        XCTAssertTrue(nested.recovery.contains("verified profile"))

        let denied = SigningReadinessDiagnostics.profileFailure(
            context: "Main app · \(bundleIdentifier)",
            message: "Entitlement compatibility failed for profile ‘Test’ and bundle ‘\(bundleIdentifier)’: entitlement not granted",
            recovery: "Remove the request or choose a profile that grants it.",
            nested: false)
        XCTAssertEqual(denied.code, .unauthorizedEntitlement)
        XCTAssertEqual(denied.severity, .blocking)
        XCTAssertEqual(denied.destination, .packageOptions)
        XCTAssertTrue(denied.context.contains(bundleIdentifier))

        let teamMismatch = SigningReadinessDiagnostics.profileFailure(
            context: "Widget · com.example.libraryapp.widget",
            message: "Profile Team ID does not match selected identity team.",
            recovery: "Choose a profile from the same team.", nested: true)
        XCTAssertEqual(teamMismatch.code, .teamIdentifierMismatch)

        let bundleMismatch = SigningReadinessDiagnostics.profileFailure(
            context: "Main app · \(bundleIdentifier)",
            message: "Authenticated App ID does not cover this bundle identifier.",
            recovery: "Choose a matching profile.", nested: false)
        XCTAssertEqual(bundleMismatch.code, .bundleIdentifierMismatch)

        let unverified = SigningReadinessDiagnostics.profileFailure(
            context: "Main app · \(bundleIdentifier)",
            message: "The profile does not have a verified CMS signature.",
            recovery: "Import a verified profile.", nested: false)
        XCTAssertEqual(unverified.code, .invalidOrUnverifiedProfile)
    }

    func testReadinessSeparatesCancellationFromFinalVerificationFailure() {
        let cancelled = SigningReadinessDiagnostics.signingCancelled(
            context: "Demo.ipa", recovery: "Retry when ready.")
        XCTAssertEqual(cancelled.code, .signingCancelled)
        XCTAssertEqual(cancelled.severity, .warning)

        let verification = SigningReadinessDiagnostics.finalVerificationFailure(
            context: "Demo.ipa", message: "Final signature verification failed.",
            recovery: "Inspect the package and retry after correcting it.")
        XCTAssertEqual(verification.code, .finalVerificationFailure)
        XCTAssertEqual(verification.severity, .blocking)
    }

    private func identityInput(
        reference: String,
        label: String = "Apple Development: developer@example.test",
        team: String? = "TEAMID",
        notBefore: Date? = Date().addingTimeInterval(-86_400),
        notAfter: Date? = Date().addingTimeInterval(30 * 86_400),
        keyStatus: PKCS12Identity.SigningKeyStatus = .available(algorithm: "RSA"),
        associationVerified: Bool = true
    ) -> SigningIdentityDiagnosticInput {
        SigningIdentityDiagnosticInput(
            stableReference: reference,
            label: label,
            teamIdentifier: team,
            notBefore: notBefore,
            notAfter: notAfter,
            keyStatus: keyStatus,
            certificateKeyMatchVerified: associationVerified)
    }

    func testIdentityDiagnosticsReportValidityKeyAndTeamBlockers() {
        let now = Date()
        let assessments = SigningPreparationDiagnostics.assessIdentities(
            [
                identityInput(reference: "expired", notAfter: now.addingTimeInterval(-1)),
                identityInput(reference: "future", notBefore: now.addingTimeInterval(3_600)),
                identityInput(reference: "unknown-window", notBefore: nil),
                identityInput(reference: "missing-key", keyStatus: .unavailable),
                identityInput(reference: "unsupported-key", keyStatus: .unsupported),
                identityInput(reference: "unverified-pair", associationVerified: false),
                identityInput(reference: "missing-team", team: nil),
            ], now: now)

        XCTAssertTrue(
            assessments.first { $0.id == "expired" }?.blockers.contains {
                $0.message.contains("expired")
            } == true)
        XCTAssertTrue(
            assessments.first { $0.id == "future" }?.blockers.contains {
                $0.message.contains("not valid until")
            } == true)
        XCTAssertTrue(
            assessments.first { $0.id == "unknown-window" }?.blockers.contains {
                $0.message.contains("validity period")
            } == true)
        XCTAssertTrue(
            assessments.first { $0.id == "missing-key" }?.blockers.contains {
                $0.message.contains("private signing key")
            } == true)
        XCTAssertTrue(
            assessments.first { $0.id == "unsupported-key" }?.blockers.contains {
                $0.message.contains("unsupported")
            } == true)
        XCTAssertTrue(
            assessments.first { $0.id == "unverified-pair" }?.blockers.contains {
                $0.message.contains("not been cryptographically matched")
            } == true)
        XCTAssertTrue(
            assessments.first { $0.id == "missing-team" }?.blockers.contains {
                $0.message.contains("Team ID")
            } == true)
    }

    func testIdentityDiagnosticsDistinguishDuplicateCertificatesFromAmbiguousLabels() {
        let assessments = SigningPreparationDiagnostics.assessIdentities([
            identityInput(reference: "fingerprint-a"),
            identityInput(reference: "fingerprint-b"),
            identityInput(reference: "fingerprint-a"),
        ])

        XCTAssertTrue(assessments[0].warnings.contains { $0.message.contains("More than one distinct certificate") })
        XCTAssertTrue(assessments[1].warnings.contains { $0.message.contains("More than one distinct certificate") })
        XCTAssertTrue(assessments[0].blockers.contains { $0.message.contains("stored more than once") })
        XCTAssertTrue(assessments[2].blockers.contains { $0.message.contains("stored more than once") })
    }

    func testProfileEligibilityReportsCreationExpiryAndExactDeviceScope() throws {
        let now = Date()
        let notYetValid = try profile(
            uuid: "FUTURE", creation: now.addingTimeInterval(3_600))
        let expired = try profile(
            uuid: "EXPIRED", expiration: now.addingTimeInterval(-1))
        let deviceScoped = try profile(
            uuid: "DEVICE",
            provisionedDevices: ["DEVICE-A"],
            provisionsAllDevices: false)
        let inputs = [notYetValid, expired, deviceScoped]

        let assessments = SigningPreparationDiagnostics.assessProfiles(
            for: bundleIdentifier,
            profiles: inputs,
            identityTeam: "TEAMID",
            identityCertificateDER: certificate,
            identityIsUsable: true,
            deviceUDID: "DEVICE-B",
            now: now)
        XCTAssertTrue(
            assessments.first { $0.uuid == "FUTURE" }?.blockers.contains {
                $0.message.contains("not valid until")
            } == true)
        XCTAssertTrue(
            assessments.first { $0.uuid == "EXPIRED" }?.blockers.contains {
                $0.message.contains("expired")
            } == true)
        XCTAssertTrue(
            assessments.first { $0.uuid == "DEVICE" }?.blockers.contains {
                $0.message.contains("does not provision the selected device")
            } == true)

        let matchingDevice = SigningPreparationDiagnostics.assessProfiles(
            for: bundleIdentifier,
            profiles: [deviceScoped],
            identityTeam: "TEAMID",
            identityCertificateDER: certificate,
            identityIsUsable: true,
            deviceUDID: "DEVICE-A",
            now: now)
        XCTAssertTrue(matchingDevice[0].isSelectable)
        let noDevice = SigningPreparationDiagnostics.assessProfiles(
            for: bundleIdentifier,
            profiles: [deviceScoped],
            identityTeam: "TEAMID",
            identityCertificateDER: certificate,
            identityIsUsable: true,
            deviceUDID: nil,
            now: now)
        XCTAssertTrue(noDevice[0].blockers.contains { $0.message.contains("no target UDID") })
    }

    func testEntitlementCompatibilityBlocksMissingRequestsAndValueFailures() throws {
        let granted = try profile(
            extraEntitlements: ["get-task-allow": false])
        let assessment = SigningPreparationDiagnostics.assessProfiles(
            for: bundleIdentifier,
            profiles: [granted],
            identityTeam: "TEAMID",
            identityCertificateDER: certificate,
            identityIsUsable: true,
            deviceUDID: "DEVICE-A",
            requestedEntitlements: [
                "get-task-allow": true,
                "com.apple.developer.healthkit": true,
            ],
            selectedAppGroups: ["group.example.not-granted"])
        XCTAssertFalse(assessment[0].isSelectable)
        XCTAssertTrue(
            assessment[0].blockers.contains {
                $0.message.contains("get-task-allow")
            })
        XCTAssertTrue(
            assessment[0].blockers.contains {
                $0.message.contains("com.apple.developer.healthkit")
            })
        XCTAssertTrue(
            assessment[0].blockers.contains {
                $0.message.contains("group.example.not-granted")
            })
    }

    func testConflictingProfilesWithDuplicateUUIDsAreNeverSelectable() throws {
        let eligiblePayload = try profile(uuid: "DUPLICATE-UUID")
        let conflictingPayload = try profile(
            uuid: "DUPLICATE-UUID",
            certificate: Data([0x01]))
        let profiles = [eligiblePayload, conflictingPayload]

        let assessments = SigningPreparationDiagnostics.assessProfiles(
            for: bundleIdentifier,
            profiles: profiles,
            identityTeam: "TEAMID",
            identityCertificateDER: certificate,
            identityIsUsable: true)
        XCTAssertEqual(assessments.count, 2)
        XCTAssertTrue(assessments.allSatisfy { !$0.isSelectable })
        XCTAssertEqual(Set(assessments.map(\.id)).count, 2)
        XCTAssertTrue(
            assessments.allSatisfy {
                $0.blockers.contains { $0.message.contains("profile assignment is ambiguous") }
            })

        let selectable = SigningPreparationDiagnostics.selectableProfiles(
            for: bundleIdentifier,
            profiles: profiles,
            identityTeam: "TEAMID",
            identityCertificateDER: certificate,
            identityIsUsable: true)
        XCTAssertTrue(selectable.isEmpty)
    }

    func testUntrustedProfileEntitlementsAreNeverUsedAsCompatibilityEvidence() throws {
        let untrusted = try profile(
            signatureVerified: false,
            extraEntitlements: ["get-task-allow": false])
        let assessment = SigningPreparationDiagnostics.assessProfiles(
            for: bundleIdentifier,
            profiles: [untrusted],
            identityTeam: "TEAMID",
            identityCertificateDER: certificate,
            identityIsUsable: true,
            deviceUDID: "DEVICE-A",
            requestedEntitlements: ["get-task-allow": true])

        XCTAssertFalse(assessment[0].isSelectable)
        XCTAssertTrue(assessment[0].blockers.contains { $0.message.contains("CMS signature") })
        XCTAssertFalse(assessment[0].findings.contains { $0.contains("Entitlement compatibility failed") })
    }

    func testExtensionProfilesAreAssignedByTheirAuthenticatedBundleCoverageNotName() throws {
        let main = try profile(
            uuid: "MAIN",
            appIdentifier: "TEAMID.com.example.libraryapp")
        let extensionBundle = bundleIdentifier + ".widget"
        let unrelatedButNamedForExtension = try profile(
            uuid: "com.example.libraryapp.widget.mobileprovision",
            appIdentifier: "TEAMID.com.example.other")
        let extensionProfile = try profile(
            uuid: "EXTENSION",
            appIdentifier: "TEAMID.com.example.libraryapp.widget")

        let selectable = SigningPreparationDiagnostics.selectableProfiles(
            for: extensionBundle,
            profiles: [main, unrelatedButNamedForExtension, extensionProfile],
            identityTeam: "TEAMID",
            identityCertificateDER: certificate,
            identityIsUsable: true,
            deviceUDID: "DEVICE-A",
            excludingProfileUUIDs: ["MAIN"])

        XCTAssertEqual(selectable.map(\.uuid), ["EXTENSION"])
        XCTAssertFalse(selectable.contains { $0.uuid == unrelatedButNamedForExtension.uuid })
    }

    func testExplicitWildcardCandidateRemainsAvailableWhenExactProfileExists() throws {
        let exact = try profile(uuid: "EXACT", appIdentifier: "TEAMID.\(bundleIdentifier)")
        let wildcard = try profile(uuid: "WILDCARD", appIdentifier: "TEAMID.*")
        let selectable = SigningPreparationDiagnostics.selectableProfiles(
            for: bundleIdentifier, profiles: [wildcard, exact], identityTeam: "TEAMID",
            identityCertificateDER: certificate, identityIsUsable: true, deviceUDID: "DEVICE-A")
        XCTAssertEqual(Set(selectable.map(\.uuid)), ["EXACT", "WILDCARD"])
        XCTAssertEqual(selectable.first?.uuid, "EXACT")
    }

    func testModifiedPackageBytesNoLongerMatchInspectedDiagnostics() throws {
        let package = FileManager.default.temporaryDirectory
            .appendingPathComponent("SigningStudio-stale-\(UUID().uuidString).ipa")
        defer { try? FileManager.default.removeItem(at: package) }
        try Data("inspected package bytes".utf8).write(to: package)
        let inspectedDigest = try InstallPipeline.artifactSHA256(at: package)
        XCTAssertTrue(
            SigningPreparationDiagnostics.matchesInspectedBytes(
                expectedSHA256: inspectedDigest, actualSHA256: inspectedDigest))

        let handle = try FileHandle(forWritingTo: package)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(" changed".utf8))
        try handle.close()
        let modifiedDigest = try InstallPipeline.artifactSHA256(at: package)
        XCTAssertFalse(
            SigningPreparationDiagnostics.matchesInspectedBytes(
                expectedSHA256: inspectedDigest, actualSHA256: modifiedDigest))
    }

    func testRequestBuilderPreservesLibrarySourceDigestAssignmentsAndChannel() throws {
        let report = IPAInspectionReport(
            generatedAt: Date(),
            fileName: "Example.ipa",
            packageBytes: 123,
            packageSHA256: String(repeating: "a", count: 64),
            bundleIdentifier: bundleIdentifier,
            displayName: "Example",
            version: "1.2",
            build: "42",
            minimumOSVersion: "17.0",
            architectures: ["arm64"],
            fairPlayEncrypted: false,
            executableSignatureSlotDetected: true,
            embeddedEntitlementKeys: [],
            entitlementDifferenceKeys: [],
            unsupportedEntitlementKeys: [],
            embeddedProfile: nil,
            extensionInventory: [],
            frameworkInventory: [],
            dynamicLibraryInventory: [],
            codeSignatureImages: [],
            codeSignatureLimitations: [],
            signatureInspectionError: nil,
            compatibilityFindings: [],
            archiveEntryCount: 0,
            duplicateArchivePaths: [],
            unsafeArchivePaths: [],
            structuralFindings: [],
            integrityScope: "Fixture metadata only")
        let sourceURL = URL(fileURLWithPath: "/tmp/Library/Example.ipa")
        let assignments = [bundleIdentifier: "PROFILE-1"]
        let sourceOrigin = LibraryEntry.Origin.source(URL(string: "https://feed.example/source.json")!)
        let integrity = IPAPackageIntegrityValidator.Result(
            status: .valid, findings: [], inspection: report,
            archiveMembersVerified: true)
        let context = SigningStudioPackageContext(
            packageURL: sourceURL, report: report, integrity: integrity,
            sourceOrigin: sourceOrigin)

        let edits = PackageEditOptions(displayName: "Reviewed Example")
        let injection = URL(fileURLWithPath: "/tmp/Example.dylib")
        let injectionOptions = InjectionOptions(injectIntoExtensions: true)
        let appGroups: Set<String> = ["group.example.shared"]
        let request = SigningStudioRequestBuilder.makeRequest(
            context: context,
            identityReference: "Example Identity",
            profileAssignments: assignments,
            channel: .export,
            workspaceDirectory: URL(fileURLWithPath: "/tmp/Workspace"),
            deviceUDID: nil,
            edits: edits,
            injections: [injection],
            injectionOptions: injectionOptions,
            appGroups: appGroups,
            entitlementOverrides: [:])

        guard case .local(let retainedURL) = request.source else {
            return XCTFail("Library signing preparation must retain its local package source")
        }
        XCTAssertEqual(retainedURL, sourceURL)
        XCTAssertEqual(request.expectedSourceSHA256, report.packageSHA256)
        XCTAssertEqual(request.profileAssignments, assignments)
        XCTAssertEqual(request.identityReference, "Example Identity")
        XCTAssertEqual(request.channel, .export)
        XCTAssertEqual(request.edits, edits)
        XCTAssertEqual(request.injections, [injection])
        XCTAssertEqual(request.injectionOptions, injectionOptions)
        XCTAssertEqual(request.appGroups, appGroups)
        XCTAssertEqual(context.sourceOrigin, sourceOrigin)
    }
}
