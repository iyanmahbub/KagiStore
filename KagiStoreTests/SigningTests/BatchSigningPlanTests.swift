//
//  BatchSigningPlanTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
import KagiStoreKit
@testable import KagiStore

final class BatchSigningPlanTests: XCTestCase {
    private func package(
        sourceURL: URL = URL(fileURLWithPath: "/tmp/example.ipa"),
        digest: String = String(repeating: "a", count: 64),
        assignments: [String: String] = ["com.example.app": "PROFILE-1"]
    ) -> BatchSigningPackage {
        BatchSigningPackage(
            sourceURL: sourceURL,
            sourceSHA256: digest,
            displayName: "Example",
            bundleIdentifier: "com.example.app",
            identityReference: "certificate-sha256-reference",
            profileAssignments: assignments,
            edits: nil)
    }

    func testValidReviewedPackageRequiresExplicitIdentityAndMainProfile() {
        XCTAssertTrue(BatchSigningPlanValidation.errors(for: [package()]).isEmpty)
    }

    func testExtensionBundleMustHaveItsOwnExplicitProfileAssignment() {
        let app = BatchSigningPackage(
            sourceURL: URL(fileURLWithPath: "/tmp/example.ipa"),
            sourceSHA256: String(repeating: "b", count: 64),
            displayName: "Example",
            bundleIdentifier: "com.example.app",
            extensionBundleIdentifiers: ["com.example.app.widget"],
            identityReference: "certificate-sha256-reference",
            profileAssignments: ["com.example.app": "PROFILE-1"],
            edits: nil)

        XCTAssertTrue(
            BatchSigningPlanValidation.errors(for: [app]).contains {
                $0.contains("com.example.app.widget")
            })
    }

    func testRejectsChangedOrMalformedInspectedDigest() {
        XCTAssertTrue(
            BatchSigningPlanValidation.errors(for: [package(digest: "not-a-digest")])
                .contains { $0.contains("digest") })
    }

    func testRejectsAssignmentsForBundlesOutsideReviewedPackage() {
        let invalid = package(assignments: [
            "com.example.app": "PROFILE-1",
            "com.other.app": "PROFILE-2",
        ])
        XCTAssertTrue(
            BatchSigningPlanValidation.errors(for: [invalid]).contains {
                $0.contains("do not match")
            })
    }

    func testRemovingExtensionsDoesNotRequireAssignmentsForRemovedTargets() {
        let app = BatchSigningPackage(
            sourceURL: URL(fileURLWithPath: "/tmp/example.ipa"),
            sourceSHA256: String(repeating: "d", count: 64),
            displayName: "Example",
            bundleIdentifier: "com.example.app",
            extensionBundleIdentifiers: ["com.example.app.widget"],
            identityReference: "certificate-sha256-reference",
            profileAssignments: ["com.example.app": "PROFILE-1"],
            edits: PackageEditOptions(removePlugins: true))

        XCTAssertTrue(BatchSigningPlanValidation.errors(for: [app]).isEmpty)
    }

    func testRejectsNonLocalOrUnsupportedPackageTypes() {
        let invalid = package(sourceURL: URL(string: "https://example.invalid/app.ipa")!)
        XCTAssertTrue(
            BatchSigningPlanValidation.errors(for: [invalid]).contains {
                $0.contains("local IPA or TIPA")
            })
    }

    func testSavedPackageOptionsPresetCanBeAppliedToOnePackage() throws {
        let plist = try PropertyListSerialization.data(
            fromPropertyList: ["com.apple.security.application-groups": ["group.example"]],
            format: .binary,
            options: 0)
        let preset = PackageOptionsPreset(
            name: "Widget build",
            options: PackageEditOptions(displayName: "Widget Build"),
            appGroups: ["group.example"],
            entitlementOverrides: plist)

        let configured = try BatchSigningPackage.applying(
            preset,
            to: URL(fileURLWithPath: "/tmp/example.ipa"),
            sourceSHA256: String(repeating: "c", count: 64),
            displayName: "Example",
            bundleIdentifier: "com.example.app",
            extensionBundleIdentifiers: ["com.example.app.widget"],
            identityReference: "certificate-sha256-reference",
            profileAssignments: [
                "com.example.app": "PROFILE-1",
                "com.example.app.widget": "PROFILE-2",
            ])

        XCTAssertEqual(configured.edits?.displayName, "Widget Build")
        XCTAssertEqual(configured.appGroups, ["group.example"])
        XCTAssertEqual(
            try configured.entitlementOverrides.propertyListValues()["com.apple.security.application-groups"]
                as? [String],
            ["group.example"])
        XCTAssertEqual(configured.profileAssignments["com.example.app.widget"], "PROFILE-2")
        XCTAssertTrue(BatchSigningPlanValidation.errors(for: [configured]).isEmpty)
    }
}
