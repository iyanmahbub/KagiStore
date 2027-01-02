//
//  CoreSigningExecutionJournalTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

final class CoreSigningExecutionJournalTests: XCTestCase {
    private func makePlan() -> CoreSigningPlan {
        CoreSigningPlan(
            bundleIdentifier: "com.example.app",
            inputBundleIdentifier: "com.example.app",
            inputByteCount: 128,
            inputSHA256: String(repeating: "a", count: 64),
            requiredCapabilities: SigningCapabilities(rawValue: 0),
            injectionCount: 0,
            nestedProfileCount: 0,
            profileAssignments: [],
            stages: [.inspect, .validateIdentity, .reconcileProfiles, .stageArchive, .executeSigning, .verifyOutput])
    }

    func testStageTransitionsAreRecordedInOrder() {
        var journal = CoreSigningExecutionJournal(plan: makePlan())
        journal.begin(.inspect)
        journal.complete(.inspect, detail: "com.example.app")
        journal.begin(.validateIdentity)
        journal.complete(.validateIdentity)

        XCTAssertEqual(journal.stages[0].state, .completed)
        XCTAssertEqual(journal.stages[0].detail, "com.example.app")
        XCTAssertEqual(journal.stages[1].state, .completed)
        XCTAssertEqual(journal.stages[2].state, .planned)
        XCTAssertEqual(journal.stages[3].stage, .stageArchive)
    }

    func testFailureAndCancellationAreRecordedAgainstActiveStage() {
        var failed = CoreSigningExecutionJournal(plan: makePlan())
        failed.begin(.executeSigning)
        failed.failCurrent(with: StoreError.signingFailed("fixture failure"))
        XCTAssertEqual(failed.stages[4].state, .failed)
        XCTAssertTrue(failed.stages[4].detail?.contains("fixture failure") == true)

        var cancelled = CoreSigningExecutionJournal(plan: makePlan())
        cancelled.begin(.verifyOutput)
        cancelled.failCurrent(with: CancellationError())
        XCTAssertEqual(cancelled.stages[5].state, .cancelled)
    }

    func testArtifactLifecycleCanRecordCommitPreservationAndRecovery() {
        var journal = CoreSigningExecutionJournal(plan: makePlan())
        let workspace = URL(fileURLWithPath: "/tmp/kagi-core-workspace")
        let output = URL(fileURLWithPath: "/tmp/kagi-output.ipa")
        let recovery = URL(fileURLWithPath: "/tmp/kagi-staged-output.ipa")

        journal.recordArtifact(workspace, role: "workspace")
        journal.updateArtifact(workspace, role: "workspace", state: .removed)
        journal.recordArtifact(output, role: "output", state: .preserved)
        journal.recordArtifact(recovery, role: "recovery", state: .cleanupFailed)

        XCTAssertEqual(journal.artifacts[0].state, .removed)
        XCTAssertEqual(journal.artifacts[1].state, .preserved)
        XCTAssertEqual(journal.artifacts[2].state, .cleanupFailed)
        XCTAssertTrue(journal.summary.contains("cleanupFailed"))
    }
}
