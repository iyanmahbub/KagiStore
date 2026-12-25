//
//  BatchSigningPlanTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit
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

    func testBatchPickerInspectionIsConvertedToAnExplicitReviewPlan() {
        let extensionInfo = AppBundleInfo.Extension(
            bundleIdentifier: "com.example.app.widget",
            name: "Widget",
            versionString: "1.0",
            relativePath: "PlugIns/Widget.appex")
        let report = IPAInspectionReport(
            generatedAt: Date(),
            fileName: "Example.ipa",
            packageBytes: 100,
            packageSHA256: String(repeating: "e", count: 64),
            bundleIdentifier: "com.example.app",
            displayName: "Example",
            version: "1.0",
            build: "1",
            minimumOSVersion: nil,
            architectures: ["arm64"],
            fairPlayEncrypted: false,
            executableSignatureSlotDetected: true,
            embeddedEntitlementKeys: [],
            entitlementDifferenceKeys: [],
            unsupportedEntitlementKeys: [],
            embeddedProfile: nil,
            extensionInventory: [extensionInfo],
            frameworkInventory: [],
            dynamicLibraryInventory: [],
            codeSignatureImages: [],
            codeSignatureLimitations: [],
            signatureInspectionError: nil,
            compatibilityFindings: [],
            archiveEntryCount: 2,
            duplicateArchivePaths: [],
            unsafeArchivePaths: [],
            structuralFindings: [],
            integrityScope: "Unit test fixture")
        let source = URL(fileURLWithPath: "/tmp/Example.ipa")

        let plan = BatchSigningReviewPreparation.makePackage(sourceURL: source, report: report)

        XCTAssertEqual(plan.sourceURL, source)
        XCTAssertEqual(plan.sourceSHA256, report.packageSHA256)
        XCTAssertEqual(plan.displayName, "Example")
        XCTAssertEqual(plan.bundleIdentifier, "com.example.app")
        XCTAssertEqual(plan.extensionBundleIdentifiers, ["com.example.app.widget"])
        XCTAssertEqual(plan.extensionBundlePaths, ["com.example.app.widget": "PlugIns/Widget.appex"])
        XCTAssertTrue(plan.identityReference.isEmpty)
        XCTAssertTrue(plan.profileAssignments.isEmpty)
        XCTAssertFalse(BatchSigningPlanValidation.errors(for: [plan]).isEmpty)
    }

    func testValidReviewedPackageRequiresExplicitIdentityAndMainProfile() {
        XCTAssertTrue(BatchSigningPlanValidation.errors(for: [package()]).isEmpty)
    }

    func testBatchTargetsFollowEditsAndClearingAppGroupsRestoresProfileDefaults() {
        let base = BatchSigningPackage(
            sourceURL: URL(fileURLWithPath: "/tmp/example.ipa"),
            sourceSHA256: String(repeating: "a", count: 64), displayName: "Example",
            bundleIdentifier: "com.example.app",
            extensionBundleIdentifiers: ["com.example.app.widget", "com.example.watch"],
            identityReference: "identity", profileAssignments: [:], edits: nil,
            appGroups: ["group.example"], extensionBundlePaths: [
                "com.example.app.widget": "PlugIns/Widget.appex",
                "com.example.watch": "Watch/Companion.app",
            ])
        let renamed = base.replacing(edits: PackageEditOptions(
            bundleIdentifier: "org.renamed.app", removeWatch: true))
        XCTAssertEqual(renamed.signingTargets, ["org.renamed.app", "org.renamed.app.widget"])
        XCTAssertEqual(renamed.extensionBundlePaths, base.extensionBundlePaths)
        XCTAssertNil(renamed.replacing(appGroups: []).appGroups)
    }

    func testCancellationDuringStagingRemovesPartialCopyAndPreservesOriginal() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("BatchStageCancel-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("original.ipa")
        let destination = directory.appendingPathComponent("staged.ipa")
        let originalBytes = Data(repeating: 0x5A, count: 4 * 1_048_576)
        try originalBytes.write(to: source)

        let copyTask = Task.detached {
            try await BatchSigningStager.copyFile(from: source, to: destination) { _ in
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        do {
            try await copyTask.value
            XCTFail("Cancellation after a copied chunk must abort staging.")
        } catch is CancellationError {
            // Expected: the helper stops at its next chunk boundary.
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        XCTAssertEqual(try Data(contentsOf: source), originalBytes)
    }

    func testStagingNeverOverwritesAnExistingDestination() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("BatchStageCollision-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("source.ipa")
        let destination = directory.appendingPathComponent("staged.ipa")
        let original = Data("source bytes".utf8)
        let prior = Data("do not overwrite".utf8)
        try original.write(to: source)
        try prior.write(to: destination)

        do {
            try await BatchSigningStager.copyFile(from: source, to: destination)
            XCTFail("Exclusive staging must reject an existing destination.")
        } catch is POSIXError {
            // O_EXCL ensures a collision is a failure, not an overwrite.
        }
        XCTAssertEqual(try Data(contentsOf: destination), prior)
        XCTAssertEqual(try Data(contentsOf: source), original)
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
        let inspected = package()
        let matching = String(repeating: "A", count: 64)
        let mismatch = String(repeating: "b", count: 64)
        XCTAssertTrue(inspected.matchesReviewedSourceDigest(matching))
        XCTAssertFalse(inspected.matchesReviewedSourceDigest(mismatch))
        XCTAssertTrue(inspected.matchesStagedSource(
            sourceDigestBefore: matching,
            sourceDigestAfter: matching,
            stagedDigest: matching))
        XCTAssertFalse(inspected.matchesStagedSource(
            sourceDigestBefore: matching,
            sourceDigestAfter: mismatch,
            stagedDigest: matching))
        XCTAssertFalse(inspected.matchesStagedSource(
            sourceDigestBefore: matching,
            sourceDigestAfter: matching,
            stagedDigest: mismatch))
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

    func testInstallRequestsRetainIndependentPerPackageChoices() throws {
        let first = BatchSigningPackage(
            sourceURL: URL(fileURLWithPath: "/tmp/first.ipa"),
            sourceSHA256: String(repeating: "1", count: 64),
            displayName: "First",
            bundleIdentifier: "com.example.first",
            identityReference: "identity-one",
            profileAssignments: ["com.example.first": "PROFILE-ONE"],
            edits: PackageEditOptions(displayName: "First Custom"),
            entitlementOverrides: EntitlementOverrides(["example.request": "one"]))
        let second = BatchSigningPackage(
            sourceURL: URL(fileURLWithPath: "/tmp/second.ipa"),
            sourceSHA256: String(repeating: "2", count: 64),
            displayName: "Second",
            bundleIdentifier: "com.example.second",
            identityReference: "identity-two",
            profileAssignments: ["com.example.second": "PROFILE-TWO"],
            edits: PackageEditOptions(displayName: "Second Custom"),
            entitlementOverrides: EntitlementOverrides(["example.request": "two"]))
        let workspace = URL(fileURLWithPath: "/tmp/SigningRuns")
        let batchID = UUID()
        let firstRequest = try first.makeInstallRequest(
            stagedURL: workspace.appendingPathComponent("first.ipa"),
            workspaceDirectory: workspace.appendingPathComponent("first"),
            expectedSourceSHA256: first.sourceSHA256,
            stagedInjections: [workspace.appendingPathComponent("payload-0/one.dylib")],
            batchID: batchID,
            batchItemID: first.id,
            signingPresetID: nil,
            signingPresetName: nil,
            signingPolicy: nil)
        let secondRequest = try second.makeInstallRequest(
            stagedURL: workspace.appendingPathComponent("second.ipa"),
            workspaceDirectory: workspace.appendingPathComponent("second"),
            expectedSourceSHA256: second.sourceSHA256,
            stagedInjections: [],
            batchID: batchID,
            batchItemID: second.id,
            signingPresetID: nil,
            signingPresetName: nil,
            signingPolicy: nil)

        XCTAssertEqual(firstRequest.identityReference, "identity-one")
        XCTAssertEqual(firstRequest.profileAssignments["com.example.first"], "PROFILE-ONE")
        XCTAssertEqual(firstRequest.edits?.displayName, "First Custom")
        XCTAssertEqual(firstRequest.injections, [workspace.appendingPathComponent("payload-0/one.dylib")])
        let firstEntitlement = try firstRequest.entitlementOverrides.propertyListValues()
        XCTAssertEqual(firstEntitlement["example.request"] as? String, "one")
        XCTAssertEqual(secondRequest.identityReference, "identity-two")
        XCTAssertEqual(secondRequest.profileAssignments["com.example.second"], "PROFILE-TWO")
        XCTAssertEqual(secondRequest.edits?.displayName, "Second Custom")
        let secondEntitlement = try secondRequest.entitlementOverrides.propertyListValues()
        XCTAssertEqual(secondEntitlement["example.request"] as? String, "two")
        XCTAssertNotEqual(firstRequest.signingBatchItemID, secondRequest.signingBatchItemID)
    }

    @MainActor
    func testBatchResultsAreIndependentAndBatchRetrySelectsOnlyFailedItems() throws {
        let batchID = UUID()
        let otherBatchID = UUID()
        let succeededID = UUID()
        let failedID = UUID()
        let cancelledID = UUID()
        let pendingID = UUID()
        let otherFailedID = UUID()
        let items = [
            DownloadStore.Item(
                id: succeededID, title: "Success", state: .finished(URL(fileURLWithPath: "/tmp/success.ipa")),
                installProgress: nil, isInstall: true,
                signingBatchID: batchID, signingBatchItemID: succeededID, canRetry: false),
            DownloadStore.Item(
                id: failedID, title: "Failure", state: .failed("signing failed"),
                installProgress: nil, isInstall: true,
                signingBatchID: batchID, signingBatchItemID: failedID, canRetry: true),
            DownloadStore.Item(
                id: cancelledID, title: "Cancelled", state: .cancelled,
                installProgress: nil, isInstall: true,
                signingBatchID: batchID, signingBatchItemID: cancelledID, canRetry: true),
            DownloadStore.Item(
                id: pendingID, title: "Pending", state: .queued,
                installProgress: nil, isInstall: true,
                signingBatchID: batchID, signingBatchItemID: pendingID),
            DownloadStore.Item(
                id: otherFailedID, title: "Other batch failure", state: .failed("failed"),
                installProgress: nil, isInstall: true,
                signingBatchID: otherBatchID, signingBatchItemID: otherFailedID, canRetry: true),
        ]

        let summary = try XCTUnwrap(
            DownloadStore.makeBatchSummaries(items: items, order: [batchID]).first)
        XCTAssertEqual(summary.total, 4)
        XCTAssertEqual(summary.succeeded, 1)
        XCTAssertEqual(summary.failed, 1)
        XCTAssertEqual(summary.cancelled, 1)
        XCTAssertEqual(summary.active, 1)
        XCTAssertFalse(summary.isComplete)
        XCTAssertEqual(
            DownloadStore.failedRetryIDs(in: items, batchID: batchID), [failedID])
        XCTAssertEqual(
            DownloadStore.failedRetryIDs(in: items, batchID: otherBatchID), [otherFailedID])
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
