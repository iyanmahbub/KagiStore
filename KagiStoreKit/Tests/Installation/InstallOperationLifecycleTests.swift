//
//  InstallOperationLifecycleTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

final class InstallOperationLifecycleTests: XCTestCase {
    private func operation(
        bundle: String? = "com.example.app"
    ) -> InstallOperation {
        InstallOperation(
            id: UUID(), title: "Example.ipa", bundleIdentifier: bundle,
            deviceUDID: "device-1", route: "Signed IPA export")
    }

    private var sampleObstacle: RuntimeInstallObstacle {
        InstallObstacleMapper.map(
            InstallFailure.identityUnavailable("no certificate"), at: .signing)
    }

    // MARK: - Transitions

    func testWorkMovesForwardInOrder() {
        var operation = self.operation()
        XCTAssertTrue(operation.advance(to: .preparing))
        XCTAssertTrue(operation.advance(to: .verifyingPackage))
        XCTAssertTrue(operation.advance(to: .signing))
        XCTAssertTrue(operation.advance(to: .prepared))
        XCTAssertEqual(operation.state, .prepared)
    }

    func testAnOperationCannotSkipToInstalled() {
        var operation = self.operation()
        XCTAssertFalse(operation.advance(to: .deviceReported))
        XCTAssertFalse(operation.advance(to: .prepared))
        XCTAssertEqual(operation.state, .queued)
    }

    func testAStopIsReachableFromWorkInFlight() {
        var operation = self.operation()
        _ = operation.advance(to: .preparing)
        XCTAssertTrue(operation.state.canTransition(to: .failed))
        XCTAssertTrue(operation.state.canTransition(to: .cancelled))
    }

    func testADeviceReportedOperationCannotBeFailed() {
        var waiting = operation()
        _ = waiting.advance(to: .preparing)
        _ = waiting.advance(to: .prepared)
        _ = waiting.advance(to: .awaitingDeviceEvidence)
        XCTAssertFalse(waiting.state.canTransition(to: .failed))
        XCTAssertFalse(waiting.state.canTransition(to: .cancelled))
    }

    func testAStoppedOperationRestartsOnlyFromQueued() {
        var operation = self.operation()
        _ = operation.advance(to: .preparing)
        _ = operation.advance(to: .signing)
        _ = operation.fail(
            sampleObstacle,
            recovery: InstallRecoveryPlan.plan(for: sampleObstacle, attempts: 1))
        XCTAssertEqual(operation.state, .failed)
        XCTAssertFalse(operation.state.canTransition(to: .signing))
        XCTAssertTrue(operation.restart())
        XCTAssertEqual(operation.state, .queued)
        XCTAssertEqual(operation.attempts, 2)
    }

    func testStageMappingFollowsThePipeline() {
        XCTAssertEqual(InstallOperationState.state(for: .validating), .preparing)
        XCTAssertEqual(InstallOperationState.state(for: .downloading), .preparing)
        XCTAssertEqual(InstallOperationState.state(for: .inspecting), .verifyingPackage)
        XCTAssertEqual(InstallOperationState.state(for: .signing), .signing)
        XCTAssertEqual(InstallOperationState.state(for: .packaging), .prepared)
        XCTAssertEqual(InstallOperationState.state(for: .delivering), .handingOff)
        XCTAssertEqual(InstallOperationState.state(for: .finished), .awaitingDeviceEvidence)
    }

    // MARK: - Evidence

    func testAPreparedPackageIsNotInstalled() {
        var operation = self.operation()
        _ = operation.advance(to: .preparing)
        _ = operation.advance(to: .signing)
        _ = operation.record(evidence: .prepared(URL(fileURLWithPath: "/tmp/app.ipa")))
        XCTAssertEqual(operation.state, .prepared)
        XCTAssertFalse(operation.report.isInstalled)
        XCTAssertEqual(operation.report.state, .prepared)
    }

    func testAHandoffIsNotInstalled() {
        var operation = self.operation()
        _ = operation.advance(to: .preparing)
        _ = operation.advance(to: .prepared)
        _ = operation.advance(to: .handingOff)
        _ = operation.record(evidence: .handedOff(.otaLink))
        XCTAssertEqual(operation.state, .handedOff)
        XCTAssertFalse(operation.report.isInstalled)
        XCTAssertTrue(operation.report.detail.contains("not an installation"))
    }

    func testInstallationProxyReceiptStillWaitsForDeviceListing() {
        var operation = self.operation()
        _ = operation.advance(to: .preparing)
        _ = operation.advance(to: .prepared)
        _ = operation.advance(to: .handingOff)
        _ = operation.record(
            evidence: .installationProxyCompleted(
                deviceUDID: "device-1", sha256: String(repeating: "a", count: 64)))
        XCTAssertEqual(operation.state, .awaitingDeviceEvidence)
        XCTAssertFalse(operation.report.isInstalled)
        XCTAssertTrue(operation.report.detail.contains("InstallationProxy completed"))
    }

    func testEvidenceCannotClaimADeviceReport() {
        var operation = self.operation()
        _ = operation.advance(to: .preparing)
        _ = operation.advance(to: .prepared)
        XCTAssertFalse(
            operation.record(
                evidence: .deviceReported(
                    bundleIdentifier: "com.example.app", version: "1.0")))
        XCTAssertFalse(operation.report.isInstalled)
    }

    func testOnlyADeviceReportFinishesTheOperation() {
        var operation = self.operation()
        _ = operation.advance(to: .preparing)
        _ = operation.advance(to: .prepared)
        _ = operation.advance(to: .handedOff)
        _ = operation.advance(to: .awaitingDeviceEvidence)
        XCTAssertFalse(operation.report.isInstalled)
        XCTAssertTrue(
            operation.recordDeviceReport(
                bundleIdentifier: "com.example.app", version: "1.4"))
        XCTAssertTrue(operation.report.isInstalled)
        XCTAssertEqual(operation.deviceReportedVersion, "1.4")
        XCTAssertEqual(operation.history.last?.state, .deviceReported)
    }

    func testADeviceReportForAnotherBundleIsRefused() {
        var operation = self.operation()
        _ = operation.advance(to: .preparing)
        _ = operation.advance(to: .prepared)
        _ = operation.advance(to: .awaitingDeviceEvidence)
        XCTAssertFalse(
            operation.recordDeviceReport(
                bundleIdentifier: "com.other.app", version: "1.0"))
        XCTAssertEqual(operation.state, .awaitingDeviceEvidence)
    }

    func testADeviceReportWithoutAVersionIsRefused() {
        var operation = self.operation()
        _ = operation.advance(to: .preparing)
        _ = operation.advance(to: .prepared)
        _ = operation.advance(to: .awaitingDeviceEvidence)
        XCTAssertFalse(
            operation.recordDeviceReport(bundleIdentifier: "com.example.app", version: " "))
        XCTAssertEqual(operation.state, .awaitingDeviceEvidence)
    }

    func testAnOlderReportIsPresenceNotCurrency() {
        var operation = self.operation()
        _ = operation.advance(to: .preparing)
        _ = operation.advance(to: .prepared)
        _ = operation.advance(to: .awaitingDeviceEvidence)
        _ = operation.recordDeviceReport(bundleIdentifier: "com.example.app", version: "1.0")
        XCTAssertFalse(
            DeviceInstallEvidence.isCurrent(operation.evidence, expectingVersion: "2.0"))
        XCTAssertTrue(operation.report.isInstalled)
    }

    func testTheSignedResultMaySupplyTheBundleIdentity() {
        var operation = self.operation(bundle: nil)
        operation.adopt(bundleIdentifier: "com.example.signed")
        XCTAssertEqual(operation.bundleIdentifier, "com.example.signed")
        operation.adopt(bundleIdentifier: "com.example.other")
        XCTAssertEqual(operation.bundleIdentifier, "com.example.signed")
    }

    // MARK: - Cancellation and history

    func testCancellationIsRecordedAsCancellation() {
        var operation = self.operation()
        _ = operation.advance(to: .preparing)
        XCTAssertTrue(operation.cancel())
        XCTAssertEqual(operation.state, .cancelled)
        XCTAssertEqual(operation.obstacle?.obstacle, .cancelled)
        XCTAssertFalse(operation.report.isInstalled)
        XCTAssertEqual(operation.recovery?.action, .retryInstallation)
    }

    func testHistoryIsBounded() {
        var operation = self.operation()
        for _ in 0..<60 {
            _ = operation.advance(to: .preparing)
            _ = operation.cancel()
            _ = operation.restart()
        }
        XCTAssertLessThanOrEqual(operation.history.count, InstallOperation.historyLimit)
        XCTAssertGreaterThan(operation.history.count, 1)
    }

    func testEveryMoveIsRecordedWithItsTime() {
        var operation = self.operation()
        let before = operation.history.count
        _ = operation.advance(to: .preparing, detail: "validating")
        XCTAssertEqual(operation.history.count, before + 1)
        XCTAssertEqual(operation.history.last?.detail, "validating")
        XCTAssertEqual(operation.updatedAt, operation.history.last?.at)
    }

    func testTheOperationCarriesNoRequestText() {
        let operation = self.operation()
        let text = [
            operation.title, operation.route ?? "", operation.report.detail,
            operation.history.compactMap(\.detail).joined(separator: " "),
        ].joined(separator: " ")
        for secret in ["password", "token", "pairing", "http"] {
            XCTAssertFalse(text.lowercased().contains(secret), secret)
        }
    }
}
