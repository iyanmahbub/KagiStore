//
//  RuntimeObstacleMappingTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

final class RuntimeObstacleMappingTests: XCTestCase {
    private func obstacle(_ failure: InstallFailure, _ stage: InstallStage = .signing)
        -> InstallObstacle?
    {
        InstallObstacleMapper.map(failure, at: stage).obstacle
    }

    func testCancellationMapsToItself() {
        XCTAssertEqual(obstacle(.cancelled), .cancelled)
    }

    func testAMissingIdentityIsNamed() {
        XCTAssertEqual(obstacle(.identityUnavailable("none")), .missingSigningIdentity)
    }

    func testAnExpiredProfileIsAProfileProblem() {
        XCTAssertEqual(
            obstacle(.profileRejected("The provisioning profile has expired")),
            .missingProfile)
    }

    func testAnUnrecognisedProfileRefusalStillNamesTheProfile() {
        XCTAssertEqual(
            obstacle(.profileRejected("the request was refused")),
            .missingProfile)
    }

    func testABadSignatureIsNamed() {
        XCTAssertEqual(
            obstacle(.signingFailed("codesign rejected the signature")),
            .invalidSignature("codesign rejected the signature"))
    }

    func testAnEntitlementRefusalIsAProfileProblem() {
        XCTAssertEqual(
            obstacle(.signingFailed("the entitlement get-task-allow was refused")),
            .missingProfile)
    }

    func testATwoFactorCodeMapsToItsObstacle() {
        XCTAssertEqual(
            obstacle(.signingFailed("The verification code was rejected")),
            .twoFactorRejected)
    }

    func testAnEndedSessionAsksForSignIn() {
        guard
            case .authenticationRequired? = obstacle(
                .signingFailed("Session expired; sign in again"))
        else { return XCTFail("expected a sign-in requirement") }
    }

    func testARefusedSignInIsItsOwnObstacle() {
        guard
            case .authenticationFailed(let detail)? = obstacle(
                .signingFailed("Authentication failed for the account"))
        else { return XCTFail("expected an authentication failure") }
        XCTAssertTrue(detail.contains("Authentication failed"))
    }

    func testAMissingTransportIsNamed() {
        XCTAssertEqual(
            obstacle(.channelUnavailable("no authenticated device-session transport")),
            .transportUnavailable)
    }

    func testATimeoutKeepsTheTransportTimeout() {
        XCTAssertEqual(
            obstacle(.deliveryFailed("the connection timed out"), .delivering),
            .timedOut(seconds: InstallObstacleMapper.transportTimeoutSeconds))
    }

    func testADisconnectionIsNamed() {
        XCTAssertEqual(
            obstacle(.deliveryFailed("the device disconnected"), .delivering),
            .deviceDisconnected)
    }

    func testAVerificationFailureIsNamed() {
        XCTAssertEqual(
            obstacle(.invalidPackage("the archive digest does not match"), .inspecting),
            .verificationFailed("the archive digest does not match"))
    }

    func testAnUnrecognisedFailureIsNotGivenACause() {
        let runtime = InstallObstacleMapper.map(
            InstallFailure.invalidPackage("this is not a package"), at: .validating)
        XCTAssertNil(runtime.obstacle)
        XCTAssertFalse(runtime.isMapped)
        XCTAssertEqual(runtime.identifier, "unmapped")
        XCTAssertTrue(runtime.guidance.contains { $0.contains("Nothing was installed") })
        XCTAssertTrue(
            runtime.guidance.contains { $0.contains("not recognised exactly") }
                || runtime.guidance.contains { $0.contains("Check the detail") })
    }

    func testAnUnrecognisedErrorIsGenericButKeepsItsStage() {
        struct Odd: Error {}
        let runtime = InstallObstacleMapper.map(Odd(), at: .delivering)
        XCTAssertNil(runtime.obstacle)
        XCTAssertEqual(runtime.stage, .transport)
        XCTAssertEqual(runtime.retryDisposition, .verifyBeforeRetry)
    }

    func testTargetFailuresAreTypedNotParsed() {
        XCTAssertEqual(
            InstallObstacleMapper.map(
                targetError: .pairingRequired(deviceName: "iPhone")
            ).obstacle,
            .missingPairingRecord)
        XCTAssertEqual(
            InstallObstacleMapper.map(
                targetError: .unsupportedPairingIdentity(deviceName: "iPhone", detail: "lockdown")
            ).obstacle,
            .transportUnavailable)
        XCTAssertEqual(
            InstallObstacleMapper.map(targetError: .channelUnavailable(channel: .tunnel, reason: "x"))
                .obstacle,
            .transportUnavailable)
        XCTAssertNil(InstallObstacleMapper.map(targetError: .noDeviceSelected).obstacle)
    }

    func testEveryMappedObstacleCarriesGuidance() {
        let failures: [InstallFailure] = [
            .cancelled, .identityUnavailable("x"),
            .profileRejected("provisioning profile expired"),
            .signingFailed("signature invalid"),
            .deliveryFailed("timeout"),
            .downloadFailed("network unreachable"),
        ]
        for failure in failures {
            let runtime = InstallObstacleMapper.map(failure, at: .signing)
            if runtime.obstacle != nil {
                XCTAssertEqual(runtime.guidance, runtime.obstacle?.nextSteps, "\(failure)")
            }
        }
    }

    func testTheStagePrefersTheObstacleOverThePipelineStep() {
        let runtime = InstallObstacleMapper.map(
            InstallFailure.channelUnavailable("no pairing record"), at: .delivering)
        XCTAssertEqual(runtime.obstacle, .missingPairingRecord)
        XCTAssertEqual(runtime.stage, .pairing)
    }

    // MARK: - Redaction

    func testAccountNamesAreRemoved() {
        let text = InstallObstacleMapper.redacted("Sign-in for someone@example.com was refused.")
        XCTAssertFalse(text.contains("someone@example.com"))
        XCTAssertTrue(text.contains("<account>"))
    }

    func testCredentialValuesAreRemoved() {
        let text = InstallObstacleMapper.redacted("password: hunter2 was rejected")
        XCTAssertFalse(text.contains("hunter2"))
        XCTAssertTrue(text.contains("<redacted>"))
    }

    func testDigestsAndPayloadsAreRemoved() {
        let digest = String(repeating: "a", count: 64)
        let payload = String(repeating: "QUJD", count: 20)
        let text = InstallObstacleMapper.redacted("digest \(digest) payload \(payload)")
        XCTAssertFalse(text.contains(digest))
        XCTAssertFalse(text.contains(payload))
    }

    func testLongTextIsCapped() {
        let text = InstallObstacleMapper.redacted(String(repeating: "word ", count: 200))
        XCTAssertLessThanOrEqual(text.count, 241)
    }

    func testMappingNeverCarriesACredential() {
        let runtime = InstallObstacleMapper.map(
            InstallFailure.signingFailed("authentication failed for a@b.co with password: s3cret"),
            at: .signing)
        XCTAssertFalse(runtime.summary.contains("a@b.co"))
        XCTAssertFalse(runtime.summary.contains("s3cret"))
        XCTAssertFalse((runtime.preservedDetail ?? "").contains("s3cret"))
    }
}
