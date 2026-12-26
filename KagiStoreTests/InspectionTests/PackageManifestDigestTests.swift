//
//  PackageManifestDigestTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// The manifest viewer's rows, driven directly so the presentation contract is
/// pinned without a UI test: recorded values read as recorded, absent values say
/// they are absent, and unusable values say why.
final class PackageManifestDigestTests: XCTestCase {
    private func bundle(
        path: String = "Payload/Host.app",
        parentPath: String? = nil,
        kind: PackageManifest.BundleKind = .app,
        bundleIdentifier: String? = "com.example.host",
        displayName: String? = "Host",
        version: String? = "1.0",
        build: String? = "42",
        minimumOS: String? = "17.0",
        executableReference: String? = "Host",
        executablePath: String? = "Payload/Host.app/Host",
        executablePresent: Bool? = true,
        architectures: [String] = ["arm64"],
        profileState: PackageManifest.ProfileState = .parsed,
        profileUUID: String? = "8F1C2D3E-0000-0000-0000-000000000000",
        profileSignatureVerified: Bool? = true,
        entitlementKeys: [String] = ["application-identifier"]
    ) -> PackageManifest.Bundle {
        PackageManifest.Bundle(
            path: path,
            parentPath: parentPath,
            kind: kind,
            bundleIdentifier: bundleIdentifier,
            displayName: displayName,
            version: version,
            build: build,
            minimumOS: minimumOS,
            executableReference: executableReference,
            executablePath: executablePath,
            executablePresent: executablePresent,
            architectures: architectures,
            profileState: profileState,
            profileUUID: profileUUID,
            profileSignatureVerified: profileSignatureVerified,
            entitlementKeys: entitlementKeys)
    }

    private func manifest(
        bundles: [PackageManifest.Bundle],
        findings: [PackageManifest.Finding] = [],
        nodeLimitReached: Bool = false,
        dependencyLimitReached: Bool = false
    ) -> PackageManifest {
        PackageManifest(
            packageSHA256: String(repeating: "a", count: 64),
            bundles: bundles,
            runPaths: [],
            dependencies: [],
            findings: findings,
            nodeLimitReached: nodeLimitReached,
            dependencyLimitReached: dependencyLimitReached)
    }

    private func field(
        _ card: PackageManifestDigest.BundleCard,
        _ label: String
    ) -> PackageManifestDigest.Field? {
        card.fields.first { $0.label == label }
    }

    // MARK: - Recorded values

    func testCompleteBundleReadsEveryFieldAsRecorded() {
        let cards = PackageManifestDigest.cards(for: manifest(bundles: [bundle()]))
        guard let card = cards.first else { return XCTFail("expected one card") }
        XCTAssertEqual(card.title, "Host")
        XCTAssertEqual(card.identifier, "com.example.host")
        XCTAssertFalse(card.hasIssues)
        XCTAssertEqual(field(card, "Version")?.value, "1.0")
        XCTAssertEqual(field(card, "Build")?.value, "42")
        XCTAssertEqual(field(card, "Minimum iOS")?.value, "17.0")
        XCTAssertEqual(field(card, "Architectures")?.value, "arm64")
        XCTAssertEqual(field(card, "Architectures")?.state, .recorded)
        XCTAssertEqual(field(card, "Contained in")?.value, "Top level bundle")
    }

    func testProfileRowShortensTheUUIDAndStatesTheSeal() {
        let cards = PackageManifestDigest.cards(for: manifest(bundles: [bundle()]))
        let profile = field(cards[0], "Embedded profile")
        XCTAssertEqual(profile?.state, .recorded)
        XCTAssertEqual(profile?.value, "Parsed · 8F1C2D3E · sealed")
    }

    func testUnverifiedSealIsStatedRatherThanAssumed() {
        let cards = PackageManifestDigest.cards(
            for: manifest(bundles: [bundle(profileSignatureVerified: false)]))
        XCTAssertEqual(
            field(cards[0], "Embedded profile")?.value, "Parsed · 8F1C2D3E · seal not verified")
    }

    // MARK: - Absence

    func testAbsentOptionalKeysSayNotDeclared() {
        let cards = PackageManifestDigest.cards(
            for: manifest(bundles: [
                bundle(displayName: nil, version: nil, build: nil, minimumOS: nil)
            ]))
        let card = cards[0]
        XCTAssertEqual(field(card, "Display name")?.state, .notDeclared)
        XCTAssertEqual(field(card, "Version")?.state, .notDeclared)
        XCTAssertEqual(field(card, "Minimum iOS")?.state, .notDeclared)
        XCTAssertNil(field(card, "Version")?.value)
        // A bundle id and note-worthy defaults keep the card titled and quiet.
        XCTAssertEqual(card.title, "Host.app")
        XCTAssertFalse(card.hasIssues)
    }

    func testAbsentProfileIsNotDeclaredRatherThanMalformed() {
        let cards = PackageManifestDigest.cards(
            for: manifest(bundles: [
                bundle(profileState: .absent, profileUUID: nil, profileSignatureVerified: nil)
            ]))
        XCTAssertEqual(field(cards[0], "Embedded profile")?.state, .notDeclared)
        XCTAssertFalse(cards[0].hasIssues)
    }

    func testEmptyArchitecturesAreReportedAsNotDeclared() {
        let cards = PackageManifestDigest.cards(
            for: manifest(bundles: [bundle(architectures: ["", " "])]))
        XCTAssertEqual(field(cards[0], "Architectures")?.state, .notDeclared)
    }

    // MARK: - Unusable values

    func testReferenceToAMissingExecutableIsMalformedAndAnIssue() {
        let cards = PackageManifestDigest.cards(
            for: manifest(bundles: [bundle(executablePresent: false)]))
        let card = cards[0]
        XCTAssertEqual(field(card, "Executable")?.state, .malformed)
        XCTAssertTrue(field(card, "Executable")?.value?.contains("not found") == true)
        XCTAssertTrue(card.hasIssues)
    }

    func testExecutablePresentButUnnamedIsReported() {
        let cards = PackageManifestDigest.cards(
            for: manifest(bundles: [
                bundle(executableReference: nil, executablePresent: true)
            ]))
        XCTAssertEqual(field(cards[0], "Executable")?.state, .malformed)
        XCTAssertTrue(cards[0].hasIssues)
    }

    func testMissingExecutableInAnAppReportsTheRequirement() {
        let cards = PackageManifestDigest.cards(
            for: manifest(bundles: [
                bundle(executableReference: nil, executablePresent: nil)
            ]))
        XCTAssertTrue(
            cards[0].issues.contains { $0.contains("requires an executable") })
    }

    func testMissingBundleIdentifierIsAnIssueWithAWarningTitle() {
        let cards = PackageManifestDigest.cards(
            for: manifest(bundles: [bundle(bundleIdentifier: nil)]))
        XCTAssertNil(cards[0].identifier)
        XCTAssertTrue(cards[0].hasIssues)
        XCTAssertTrue(cards[0].issues.contains { $0.contains("cannot be signed") })
    }

    func testMalformedProfileStatesWhy() {
        let cards = PackageManifestDigest.cards(
            for: manifest(bundles: [
                bundle(profileState: .malformed, profileUUID: nil, profileSignatureVerified: nil)
            ]))
        XCTAssertEqual(field(cards[0], "Embedded profile")?.state, .malformed)
        XCTAssertTrue(cards[0].issues.contains { $0.contains("could not be parsed") })
    }

    func testDuplicateProfilesAreReportedAsAmbiguous() {
        let cards = PackageManifestDigest.cards(
            for: manifest(bundles: [bundle(profileState: .duplicate)]))
        XCTAssertEqual(field(cards[0], "Embedded profile")?.state, .malformed)
        XCTAssertTrue(cards[0].issues.contains { $0.contains("ambiguous") })
    }

    // MARK: - Ordering and grouping

    func testCardsAreOrderedByKindThenPath() {
        let cards = PackageManifestDigest.cards(
            for: manifest(bundles: [
                bundle(path: "Payload/Host.app/Frameworks/Z.framework", kind: .framework),
                bundle(path: "Payload/Host.app/PlugIns/B.appex", kind: .appExtension),
                bundle(path: "Payload/Host.app", kind: .app),
                bundle(path: "Payload/Host.app/PlugIns/A.appex", kind: .appExtension),
            ]))
        XCTAssertEqual(
            cards.map(\.path),
            [
                "Payload/Host.app",
                "Payload/Host.app/PlugIns/A.appex",
                "Payload/Host.app/PlugIns/B.appex",
                "Payload/Host.app/Frameworks/Z.framework",
            ])
    }

    func testNestedBundleRecordsItsParent() {
        let cards = PackageManifestDigest.cards(
            for: manifest(bundles: [
                bundle(),
                bundle(
                    path: "Payload/Host.app/PlugIns/Widget.appex",
                    parentPath: "Payload/Host.app", kind: .appExtension,
                    bundleIdentifier: "com.example.host.widget", displayName: "Widget"),
            ]))
        XCTAssertEqual(cards[1].parentPath, "Payload/Host.app")
        XCTAssertEqual(field(cards[1], "Contained in")?.value, "Payload/Host.app")
    }

    func testOverviewCountsKindsAndIssues() {
        let overview = PackageManifestDigest.overview(
            for: manifest(
                bundles: [
                    bundle(),
                    bundle(
                        path: "Payload/Host.app/PlugIns/Widget.appex",
                        parentPath: "Payload/Host.app", kind: .appExtension,
                        bundleIdentifier: "com.example.host.widget"),
                    bundle(
                        path: "Payload/Host.app/PlugIns/Broken.appex",
                        parentPath: "Payload/Host.app", kind: .appExtension,
                        bundleIdentifier: nil, executablePresent: false),
                ],
                findings: [
                    PackageManifest.Finding(
                        id: "f1", severity: .warning, path: nil, message: "m",
                        recommendation: "r")
                ]))
        XCTAssertEqual(overview.bundleCount, 3)
        XCTAssertEqual(
            overview.countsByKind.map { "\($0.kind.rawValue):\($0.count)" },
            ["app:1", "appExtension:2"])
        XCTAssertEqual(overview.bundleIssueCount, 1)
        XCTAssertEqual(overview.findingCount, 1)
        XCTAssertFalse(overview.boundsReached)
    }

    func testOverviewReportsWhenAnalysisStoppedAtABound() {
        let overview = PackageManifestDigest.overview(
            for: manifest(bundles: [], nodeLimitReached: true))
        XCTAssertTrue(overview.boundsReached)
        XCTAssertEqual(overview.bundleCount, 0)
        XCTAssertTrue(overview.countsByKind.isEmpty)
    }

    func testEmptyManifestProducesNoCards() {
        let records = manifest(bundles: [])
        XCTAssertTrue(PackageManifestDigest.cards(for: records).isEmpty)
        XCTAssertEqual(PackageManifestDigest.overview(for: records).bundleCount, 0)
    }

    // MARK: - Device families

    func testDeviceFamiliesAreNamedNotNumbered() {
        XCTAssertEqual(DeviceFamilyLabels.name(for: "1"), "iPhone")
        XCTAssertEqual(DeviceFamilyLabels.name(for: "2"), "iPad")
        XCTAssertEqual(DeviceFamilyLabels.name(for: "6"), "Apple Watch")
    }

    func testUnknownDeviceFamilyIsNotGuessedIntoADevice() {
        XCTAssertEqual(DeviceFamilyLabels.name(for: "42"), "Family 42")
        XCTAssertEqual(DeviceFamilyLabels.name(for: ""), "Unnamed family")
    }

    func testDeviceFamilyNamesKeepOrderAndDropDuplicates() {
        XCTAssertEqual(
            DeviceFamilyLabels.names(for: ["2", "1", "2"]), ["iPad", "iPhone"])
    }
}
