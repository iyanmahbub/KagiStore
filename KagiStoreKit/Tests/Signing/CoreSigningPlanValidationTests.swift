//
//  CoreSigningPlanValidationTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

final class CoreSigningPlanValidationTests: XCTestCase {
    private let mainID = "com.example.app"
    private let extensionID = "com.example.app.widget"
    private let mainUUID = "main-profile"
    private let extensionUUID = "extension-profile"

    private func assignment(
        _ identifier: String,
        _ uuid: String,
        isMain: Bool = false
    ) -> CoreSigningPlan.ProfileAssignment {
        CoreSigningPlan.ProfileAssignment(
            bundleIdentifier: identifier,
            profileUUID: uuid,
            isMainBundle: isMain)
    }

    func testAutomaticResolutionSelectsSingleEligibleNestedProfile() throws {
        let resolved = try CoreSigningPlan.resolveProfileAssignmentUUIDs(
            signingTargets: [mainID, extensionID],
            mainBundleIdentifier: mainID,
            mainProfileUUID: mainUUID,
            explicitAssignments: [:],
            candidateProfileUUIDsByBundle: [extensionID: [extensionUUID]],
            allowsImplicitProfileSelection: true)
        XCTAssertEqual(resolved, [mainID: mainUUID, extensionID: extensionUUID])
    }

    func testAutomaticResolutionRejectsAmbiguousNestedProfiles() {
        XCTAssertThrowsError(
            try CoreSigningPlan.resolveProfileAssignmentUUIDs(
                signingTargets: [mainID, extensionID],
                mainBundleIdentifier: mainID,
                mainProfileUUID: mainUUID,
                explicitAssignments: [:],
                candidateProfileUUIDsByBundle: [
                    extensionID: [extensionUUID, "second-extension-profile"],
                ],
                allowsImplicitProfileSelection: true))
    }

    func testExplicitNestedProfileMustBeInEligibleCandidateSet() throws {
        let resolved = try CoreSigningPlan.resolveProfileAssignmentUUIDs(
            signingTargets: [mainID, extensionID],
            mainBundleIdentifier: mainID,
            mainProfileUUID: mainUUID,
            explicitAssignments: [
                mainID: mainUUID,
                extensionID: "selected-extension-profile",
            ],
            candidateProfileUUIDsByBundle: [
                extensionID: [extensionUUID, "selected-extension-profile"],
            ],
            allowsImplicitProfileSelection: false)
        XCTAssertEqual(resolved[extensionID], "selected-extension-profile")
    }

    func testExplicitNestedProfileOutsideCandidateSetIsRejected() {
        XCTAssertThrowsError(
            try CoreSigningPlan.resolveProfileAssignmentUUIDs(
                signingTargets: [mainID, extensionID],
                mainBundleIdentifier: mainID,
                mainProfileUUID: mainUUID,
                explicitAssignments: [
                    mainID: mainUUID,
                    extensionID: "unrelated-profile",
                ],
                candidateProfileUUIDsByBundle: [extensionID: [extensionUUID]],
                allowsImplicitProfileSelection: false))
    }

    func testExplicitAssignmentsCannotOmitNestedTarget() {
        XCTAssertThrowsError(
            try CoreSigningPlan.resolveProfileAssignmentUUIDs(
                signingTargets: [mainID, extensionID],
                mainBundleIdentifier: mainID,
                mainProfileUUID: mainUUID,
                explicitAssignments: [mainID: mainUUID],
                candidateProfileUUIDsByBundle: [extensionID: [extensionUUID]],
                allowsImplicitProfileSelection: false))
    }

    func testCompleteAssignmentsForEditedTargetsAreAccepted() throws {
        XCTAssertNoThrow(
            try CoreSigningPlan.validateProfileAssignmentCoverage(
                [
                    assignment(mainID, mainUUID, isMain: true),
                    assignment(extensionID, extensionUUID),
                ],
                signingTargets: [mainID, extensionID],
                mainBundleIdentifier: mainID,
                mainProfileUUID: mainUUID))
    }

    func testMainOnlyAssignmentIsAcceptedForSingleTarget() throws {
        XCTAssertNoThrow(
            try CoreSigningPlan.validateProfileAssignmentCoverage(
                [assignment(mainID, mainUUID, isMain: true)],
                signingTargets: [mainID],
                mainBundleIdentifier: mainID,
                mainProfileUUID: mainUUID))
    }

    func testMissingNestedAssignmentIsRejected() {
        XCTAssertThrowsError(
            try CoreSigningPlan.validateProfileAssignmentCoverage(
                [assignment(mainID, mainUUID, isMain: true)],
                signingTargets: [mainID, extensionID],
                mainBundleIdentifier: mainID,
                mainProfileUUID: mainUUID))
    }

    func testDuplicateAndUnexpectedAssignmentsAreRejected() {
        XCTAssertThrowsError(
            try CoreSigningPlan.validateProfileAssignmentCoverage(
                [
                    assignment(mainID, mainUUID, isMain: true),
                    assignment(extensionID, extensionUUID),
                    assignment(extensionID, "another-profile"),
                ],
                signingTargets: [mainID, extensionID],
                mainBundleIdentifier: mainID,
                mainProfileUUID: mainUUID))
        XCTAssertThrowsError(
            try CoreSigningPlan.validateProfileAssignmentCoverage(
                [
                    assignment(mainID, mainUUID, isMain: true),
                    assignment("com.example.unexpected", extensionUUID),
                ],
                signingTargets: [mainID, extensionID],
                mainBundleIdentifier: mainID,
                mainProfileUUID: mainUUID))
    }

    func testMainAssignmentMustMatchSelectedMainProfile() {
        XCTAssertThrowsError(
            try CoreSigningPlan.validateProfileAssignmentCoverage(
                [
                    assignment(mainID, "wrong-main-profile", isMain: true),
                    assignment(extensionID, extensionUUID),
                ],
                signingTargets: [mainID, extensionID],
                mainBundleIdentifier: mainID,
                mainProfileUUID: mainUUID))
    }

    func testNestedTargetCannotReuseMainProfile() {
        XCTAssertThrowsError(
            try CoreSigningPlan.validateProfileAssignmentCoverage(
                [
                    assignment(mainID, mainUUID, isMain: true),
                    assignment(extensionID, mainUUID),
                ],
                signingTargets: [mainID, extensionID],
                mainBundleIdentifier: mainID,
                mainProfileUUID: mainUUID))
    }

    func testDuplicateSigningTargetsAreRejected() {
        XCTAssertThrowsError(
            try CoreSigningPlan.validateProfileAssignmentCoverage(
                [
                    assignment(mainID, mainUUID, isMain: true),
                    assignment(extensionID, extensionUUID),
                ],
                signingTargets: [mainID, extensionID, extensionID],
                mainBundleIdentifier: mainID,
                mainProfileUUID: mainUUID))
    }
}
