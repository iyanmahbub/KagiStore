//
//  InstallRecoveryTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

final class InstallRecoveryTests: XCTestCase {
    private let policy = RetryPolicy(maxAttempts: 3, baseDelay: 1, maxDelay: 8)

    private func runtime(_ failure: InstallFailure, _ stage: InstallStage = .signing)
        -> RuntimeInstallObstacle
    {
        InstallObstacleMapper.map(failure, at: stage)
    }

    // MARK: - Actions

    func testEachObstacleNamesOneAction() {
        let expectations: [(InstallObstacle, InstallRecoveryAction)] = [
            (.missingPairingRecord, .importPairingRecord),
            (.expiredPairingRecord, .renewPairingRecord),
            (.transportUnavailable, .reconnectTransport),
            (.deviceDisconnected, .reconnectTransport),
            (.authenticationRequired(step: "x"), .retryAuthentication),
            (.authenticationFailed("x"), .retryAuthentication),
            (.twoFactorRejected, .continueTwoFactor),
            (.missingSigningIdentity, .correctSigningIdentity),
            (.missingProfile, .correctProfile),
            (.invalidSignature("x"), .resignPackage),
            (.verificationFailed("x"), .resignPackage),
            (.unsupportedCapability("x"), .reviewAttempt),
            (.installationRejected("x"), .reconcileDeviceEvidence),
            (.cancelled, .retryInstallation),
            (.timedOut(seconds: 120), .retryInstallation),
        ]
        for (obstacle, action) in expectations {
            XCTAssertEqual(InstallRecoveryPlan.action(for: obstacle), action, "\(obstacle)")
        }
        XCTAssertEqual(InstallRecoveryPlan.action(for: nil), .reviewAttempt)
    }

    func testAPairingObstacleNeedsTheUser() {
        let plan = InstallRecoveryPlan.plan(
            for: runtime(.channelUnavailable("no pairing record")), attempts: 1, policy: policy)
        XCTAssertEqual(plan.action, .importPairingRecord)
        XCTAssertTrue(plan.requiresUserAction)
        XCTAssertFalse(plan.retryEligible)
        XCTAssertTrue(plan.steps.first?.isEmpty == false)
    }

    func testARetryIsOfferedOnlyWithinTheBudget() {
        let obstacle = runtime(.deliveryFailed("the connection timed out"), .delivering)
        let first = InstallRecoveryPlan.plan(for: obstacle, attempts: 1, policy: policy)
        XCTAssertTrue(first.retryEligible)
        XCTAssertTrue(first.retryNote.contains("1 of 3"))

        let last = InstallRecoveryPlan.plan(for: obstacle, attempts: 3, policy: policy)
        XCTAssertFalse(last.retryEligible)
        XCTAssertTrue(last.retryNote.contains("No attempts left"))
    }

    func testAVerificationFailureIsGatedOnTheDeviceList() {
        let plan = InstallRecoveryPlan.plan(
            for: runtime(.deliveryFailed("the device refused the install"), .delivering),
            attempts: 1, policy: policy)
        XCTAssertEqual(plan.action, .reconcileDeviceEvidence)
        XCTAssertFalse(plan.retryEligible)
        XCTAssertTrue(plan.requiresUserAction)
    }

    func testAnUnmappedFailureSaysSo() {
        let plan = InstallRecoveryPlan.plan(
            for: runtime(.invalidPackage("something odd happened"), .validating),
            attempts: 1, policy: policy)
        XCTAssertEqual(plan.action, .reviewAttempt)
        XCTAssertTrue(plan.steps.contains { $0.contains("not recognised exactly") })
        XCTAssertFalse(plan.retryEligible)
    }

    func testAwaitingEvidenceIsNotARetry() {
        let plan = InstallRecoveryPlan.plan(for: .awaitingDeviceEvidence, attempts: 1, policy: policy)
        XCTAssertEqual(plan.action, .reconcileDeviceEvidence)
        XCTAssertFalse(plan.retryEligible)
        XCTAssertTrue(plan.requiresUserAction)
    }

    func testCancellationCanStartANewAttempt() {
        let plan = InstallRecoveryPlan.plan(for: .cancelled, attempts: 1, policy: policy)
        XCTAssertEqual(plan.action, .retryInstallation)
        XCTAssertTrue(plan.retryEligible)
        XCTAssertFalse(plan.requiresUserAction)
    }

    func testReconciledPlansCarryTheDeviceVersion() {
        let plan = InstallRecoveryPlan.reconciled(version: "2.1")
        XCTAssertTrue(plan.steps.contains { $0.contains("2.1") })
        XCTAssertFalse(plan.retryEligible)
        XCTAssertFalse(plan.requiresUserAction)
    }

    func testRunningOperationsOfferNoRetry() {
        let plan = InstallRecoveryPlan.plan(for: .signing, attempts: 1, policy: policy)
        XCTAssertFalse(plan.retryEligible)
        XCTAssertTrue(plan.retryNote.contains("still running"))
    }

    // MARK: - Duplicate protection

    private func request(
        bundle: String? = "com.example.app", device: String? = "00008110"
    ) -> InstallRequest {
        InstallRequest(
            source: .local(URL(fileURLWithPath: "/tmp/Example.ipa")),
            channel: .export,
            workspaceDirectory: URL(fileURLWithPath: "/tmp"),
            deviceUDID: device,
            expectedBundleIdentifier: bundle)
    }

    func testTheSamePackageAndDeviceShareOneKey() {
        XCTAssertEqual(
            InstallOperationKey.key(for: request()),
            InstallOperationKey.key(for: request()))
    }

    func testADifferentDeviceIsADifferentOperation() {
        XCTAssertNotEqual(
            InstallOperationKey.key(for: request()),
            InstallOperationKey.key(for: request(device: "00009999")))
    }

    func testADifferentPackageIsADifferentOperation() {
        XCTAssertNotEqual(
            InstallOperationKey.key(for: request()),
            InstallOperationKey.key(for: request(bundle: "com.example.other")))
    }

    func testAnUnknownIdentityFallsBackToTheFileName() {
        let key = InstallOperationKey.key(for: request(bundle: nil, device: nil))
        XCTAssertEqual(key.package, "example.ipa")
        XCTAssertEqual(key.device, "no-device-selected")
    }

    func testTheKeyIgnoresCaseAndWhitespace() {
        XCTAssertEqual(
            InstallOperationKey.key(for: request(bundle: "COM.Example.App", device: " ABC ")),
            InstallOperationKey.key(for: request(bundle: "com.example.app", device: "abc")))
    }
}

/// Recovery of interrupted operations: what may be restored and what is refused.
final class InterruptedOperationRecoveryTests: XCTestCase {
    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("kagistore-recovery-\(UUID().uuidString)")
    }

    private func snapshot(
        stage: String, obstacle: String? = nil
    ) -> JobCheckpointStore.Checkpoint.OperationSnapshot {
        JobCheckpointStore.Checkpoint.OperationSnapshot(
            bundleIdentifier: "com.example.app",
            deviceUDID: "00008110",
            route: "Signed IPA export",
            stage: stage,
            startedAt: Date(timeIntervalSince1970: 1_000),
            updatedAt: Date(timeIntervalSince1970: 1_100),
            obstacle: obstacle,
            recoveryAction: "resignPackage",
            recoveryAttempts: 1,
            deviceReportedVersion: nil,
            outcome: nil)
    }

    func testAnInterruptedOperationIsNotReplayed() async throws {
        let directory = temporaryDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let jobID = UUID().uuidString
        let jobStore = try JobQueueStore(persistence: FileJobQueuePersistence(directory: directory))
        let checkpointStore = JobCheckpointStore(directory: directory)
        _ = try await jobStore.enqueue(id: jobID)
        try await checkpointStore.save(
            .init(
                jobID: jobID, state: .running, step: 4, title: "Example.ipa",
                operation: snapshot(stage: "handingOff")))

        let recovered = try await JobRecoveryCoordinator().recover(
            jobStore: jobStore, checkpointStore: checkpointStore)
        let job = try XCTUnwrap(recovered.first)
        XCTAssertEqual(job.state, .interrupted)
        XCTAssertTrue(job.requiresPrerequisiteCheck)
        XCTAssertTrue(job.outcomeDescription.contains("not replayed"))
        XCTAssertEqual(job.operation?.stage, "handingOff")

        let checkpoints = try await checkpointStore.all()
        XCTAssertTrue(JobRecoveryCoordinator().requeuePlan(from: checkpoints).isEmpty)
    }

    func testAnEarlyInterruptionNeedsNoPrerequisiteCheck() async throws {
        let directory = temporaryDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let jobID = UUID().uuidString
        let jobStore = try JobQueueStore(persistence: FileJobQueuePersistence(directory: directory))
        let checkpointStore = JobCheckpointStore(directory: directory)
        _ = try await jobStore.enqueue(id: jobID)
        try await checkpointStore.save(
            .init(
                jobID: jobID, state: .running, step: 1, title: "Example.ipa",
                operation: snapshot(stage: "preparing")))

        let recovered = try await JobRecoveryCoordinator().recover(
            jobStore: jobStore, checkpointStore: checkpointStore)
        let job = try XCTUnwrap(recovered.first)
        XCTAssertFalse(job.requiresPrerequisiteCheck)
        XCTAssertTrue(job.outcomeDescription.contains("Interrupted before signing"))
    }

    func testTheJournalKeepsNoSecrets() async throws {
        let directory = temporaryDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let checkpointStore = JobCheckpointStore(directory: directory)
        try await checkpointStore.save(
            .init(
                jobID: UUID().uuidString, state: .failed, step: 4,
                title: "Example.ipa",
                operation: snapshot(stage: "failed", obstacle: "missingProfile")))

        let contents = try FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil)
        let text =
            try contents
            .filter { $0.pathExtension == "json" }
            .map { try String(contentsOf: $0, encoding: .utf8) }
            .joined()
        XCTAssertTrue(text.contains("missingProfile"))
        for secret in ["password", "token", "privateKey", "pairing", "@"] {
            XCTAssertFalse(text.lowercased().contains(secret.lowercased()), secret)
        }
    }

    func testACheckpointWrittenBeforeOperationsExistedStillDecodes() throws {
        let legacy = """
            {"jobID":"ABC","state":"running","step":2,"title":"Example.ipa",
             "updatedAt":760000000}
            """
        let decoded = try JSONDecoder().decode(
            JobCheckpointStore.Checkpoint.self, from: Data(legacy.utf8))
        XCTAssertNil(decoded.operation)
        XCTAssertEqual(decoded.step, 2)
    }
}
