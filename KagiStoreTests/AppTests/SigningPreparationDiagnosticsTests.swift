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
        expiration: Date = Date().addingTimeInterval(86_400)
    ) throws -> ProvisioningProfile {
        let entitlementData = try PropertyListSerialization.data(
            fromPropertyList: [
                "application-identifier": appIdentifier,
                "team-identifier": team,
            ],
            format: .xml,
            options: 0)
        return ProvisioningProfile(
            name: "Profile \(uuid)",
            uuid: uuid,
            teamName: "Example Team",
            teamIdentifiers: [team],
            applicationIdentifierPrefixes: [team],
            appName: "Example",
            creationDate: nil,
            expirationDate: expiration,
            entitlementsData: entitlementData,
            developerCertificates: certificate.map { [$0] } ?? [],
            provisionedDevices: nil,
            provisionsAllDevices: true,
            rawData: Data("fixture-\(uuid)".utf8),
            signatureVerified: signatureVerified)
    }

    func testCandidateRequiresBundleCoverageTrustedCurrentProfileAndCertificateTeamMatch() throws {
        let profile = try profile()
        let assessments = SigningPreparationDiagnostics.assessProfiles(
            for: bundleIdentifier,
            profiles: [profile],
            identityTeam: "TEAMID",
            identityCertificateDER: certificate)

        XCTAssertEqual(assessments.map(\.uuid), ["PROFILE-1"])
        XCTAssertTrue(assessments[0].coversTarget)
        XCTAssertTrue(assessments[0].isSelectable)
        XCTAssertTrue(assessments[0].findings.contains {
            $0.contains("OCSP freshness")
        }, "candidate status must remain explicitly advisory")
    }

    func testUntrustedExpiredAndWrongIdentityProfilesAreNotSelectable() throws {
        let profiles = [
            try profile(uuid: "UNTRUSTED", signatureVerified: false),
            try profile(uuid: "EXPIRED", expiration: Date().addingTimeInterval(-1)),
            try profile(uuid: "WRONG-CERT", certificate: Data([0x01])),
            try profile(uuid: "WRONG-TEAM", team: "OTHERTEAM",
                appIdentifier: "OTHERTEAM.com.example.libraryapp"),
            try profile(uuid: "WRONG-BUNDLE",
                appIdentifier: "TEAMID.com.example.other"),
        ]
        let assessments = SigningPreparationDiagnostics.assessProfiles(
            for: bundleIdentifier,
            profiles: profiles,
            identityTeam: "TEAMID",
            identityCertificateDER: certificate)

        XCTAssertEqual(assessments.count, profiles.count)
        XCTAssertTrue(assessments.allSatisfy { !$0.isSelectable })
        XCTAssertTrue(assessments.contains { $0.findings.contains { $0.contains("CMS/trust") } })
        XCTAssertTrue(assessments.contains { $0.findings.contains { $0.contains("expired") } })
        XCTAssertTrue(assessments.contains { $0.findings.contains { $0.contains("certificate") } })
        XCTAssertTrue(assessments.contains { !$0.coversTarget })
    }

    func testEveryBundleTargetNeedsAnExplicitNonemptyProfileAssignment() {
        let targets = [bundleIdentifier, bundleIdentifier + ".widget"]
        XCTAssertFalse(SigningPreparationDiagnostics.hasExplicitAssignments(
            for: targets, assignments: [bundleIdentifier: "PROFILE-MAIN"]))
        XCTAssertFalse(SigningPreparationDiagnostics.hasExplicitAssignments(
            for: targets, assignments: [
                bundleIdentifier: "PROFILE-MAIN",
                bundleIdentifier + ".widget": "  ",
            ]))
        XCTAssertTrue(SigningPreparationDiagnostics.hasExplicitAssignments(
            for: targets, assignments: [
                bundleIdentifier: "PROFILE-MAIN",
                bundleIdentifier + ".widget": "PROFILE-EXT",
            ]))
        XCTAssertFalse(SigningPreparationDiagnostics.hasExplicitAssignments(
            for: [], assignments: [:]))
    }

    func testModifiedPackageBytesNoLongerMatchInspectedDiagnostics() throws {
        let package = FileManager.default.temporaryDirectory
            .appendingPathComponent("SigningStudio-stale-\(UUID().uuidString).ipa")
        defer { try? FileManager.default.removeItem(at: package) }
        try Data("inspected package bytes".utf8).write(to: package)
        let inspectedDigest = try InstallPipeline.artifactSHA256(at: package)
        XCTAssertTrue(SigningPreparationDiagnostics.matchesInspectedBytes(
            expectedSHA256: inspectedDigest, actualSHA256: inspectedDigest))

        let handle = try FileHandle(forWritingTo: package)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(" changed".utf8))
        try handle.close()
        let modifiedDigest = try InstallPipeline.artifactSHA256(at: package)
        XCTAssertFalse(SigningPreparationDiagnostics.matchesInspectedBytes(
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
        let context = SigningStudioPackageContext(
            packageURL: sourceURL, report: report, sourceOrigin: sourceOrigin)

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
            appGroups: appGroups)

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
