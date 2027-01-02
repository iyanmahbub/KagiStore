//
//  AppleIDGrandSlamProtocolTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
@testable import KagiStoreKit

final class AppleIDGrandSlamProtocolTests: XCTestCase {
    func testGrandSlamTransientHTTPRetryPolicyIsNarrowAndBounded() {
        XCTAssertEqual(AppleIDGrandSlamSRPExchange.maximumTransientHTTPAttempts, 3)
        for status in [502, 503, 504] {
            XCTAssertTrue(AppleIDGrandSlamSRPExchange.shouldRetryTransientHTTPStatus(status))
        }
        for status in [400, 401, 403, 408, 429, 500, 501, 505] {
            XCTAssertFalse(AppleIDGrandSlamSRPExchange.shouldRetryTransientHTTPStatus(status))
        }
    }

    func testStatusSummaryPreservesCodeButRedactsSensitiveMessageValues() {
        let secret = "person@example.com"
        let payload: [String: Any] = [
            "Status": ["ec": -22406, "em": "Account \(secret) rejected; token abcdefghijklmnopqrstuvwxyz123456"],
            "idmsToken": "do-not-log-this-token",
        ]
        let summary = GrandSlamResponseSummary(payload: payload)

        XCTAssertEqual(summary.code, "-22406")
        XCTAssertFalse(summary.traceDescription.contains(secret))
        XCTAssertFalse(summary.traceDescription.contains("do-not-log-this-token"))
        XCTAssertTrue(summary.traceDescription.contains("Apple ec -22406"))
    }

    func testGrandSlamServerProofValidationIsBoundToExchangeTranscript() {
        let publicKey = Data(repeating: 0x11, count: 256)
        let proof = Data(repeating: 0x22, count: 32)
        let sessionKey = Data(repeating: 0x33, count: 32)
        let expected = AppleGrandSlamResponse.expectedServerProof(
            clientPublicKey: publicKey, clientProof: proof, sessionKey: sessionKey)
        XCTAssertTrue(
            AppleGrandSlamResponse.serverProofMatches(
                expected, clientPublicKey: publicKey, clientProof: proof, sessionKey: sessionKey))
        XCTAssertFalse(
            AppleGrandSlamResponse.serverProofMatches(
                Data(repeating: 0x44, count: 32), clientPublicKey: publicKey,
                clientProof: proof, sessionKey: sessionKey))
        XCTAssertFalse(
            AppleGrandSlamResponse.serverProofMatches(
                nil, clientPublicKey: publicKey, clientProof: proof, sessionKey: sessionKey))
    }

    func testGrandSlamTextBinaryAndVerificationErrorUtilities() throws {
        XCTAssertEqual(AppleGrandSlamResponse.textValue(NSNumber(value: 42)), "42")
        XCTAssertEqual(AppleGrandSlamResponse.textValue("  account  "), "account")
        let bytes = Data([0x01, 0x02, 0x03])
        XCTAssertEqual(AppleGrandSlamResponse.binaryValue(bytes), bytes)
        XCTAssertEqual(AppleGrandSlamResponse.binaryValue(bytes.base64EncodedString()), bytes)

        let body = try PropertyListSerialization.data(
            fromPropertyList: ["service_errors": [["code": "-21669", "message": "bad code"]]],
            format: .xml,
            options: 0)
        XCTAssertEqual(
            AppleGrandSlamResponse.verificationRejectionDetails(body: body, httpStatusCode: 401),
            "HTTP 401: code -21669: bad code")
        XCTAssertTrue(
            AppleGrandSlamResponse.rejectionReason(
                code: "-22406", message: "person@example.test"
            )
            .contains("Apple rejected the active Apple ID credentials"))
        XCTAssertFalse(
            AppleGrandSlamResponse.rejectionReason(
                code: "-22406", message: "person@example.test"
            )
            .contains("person@example.test"))
    }

    func testStatusParserAcceptsStringOrNumericCodesAndWrappedResponses() {
        XCTAssertEqual(
            AppleGrandSlamResponse.statusDetails(in: [
                "Response": ["Status": ["ec": NSNumber(value: -20101), "em": "Verify"]]
            ]), GrandSlamStatusDetails(code: "-20101", message: "Verify"))
        XCTAssertTrue(AppleGrandSlamResponse.isNonzeroStatusCode("bad_request"))
        XCTAssertFalse(AppleGrandSlamResponse.isNonzeroStatusCode("0"))
    }

    func testTwoFactorChallengeClassifierRequiresRecognizedAppleState() {
        XCTAssertTrue(
            AppleGrandSlamResponse.isTwoFactorChallenge([
                "Status": ["ec": -20101]
            ]))
        XCTAssertTrue(
            AppleGrandSlamResponse.isTwoFactorChallenge([
                "Status": ["au": "trustedDeviceSecondaryAuth", "ec": 0]
            ]))
        XCTAssertFalse(
            AppleGrandSlamResponse.isTwoFactorChallenge([
                "Status": ["au": "ordinary", "ec": -22406]
            ]))
    }

    func testPostVerificationContinuationRequiresCompleteSessionHeaders() {
        let response: [String: Any] = ["Status": ["ec": -22416]]
        XCTAssertFalse(
            AppleGrandSlamResponse.isPostVerificationContinuation(
                response,
                sessionHeaders: ["scnt": "csrf", "Cookie": "session=1"]))
        XCTAssertTrue(
            AppleGrandSlamResponse.isPostVerificationContinuation(
                response,
                sessionHeaders: [
                    "X-Apple-ID-Session-Id": "sid",
                    "scnt": "csrf",
                    "Cookie": "session=1",
                ]))
        XCTAssertFalse(
            AppleGrandSlamResponse.isPostVerificationContinuation(
                ["Status": ["ec": 0]],
                sessionHeaders: ["X-Apple-ID-Session-Id": "sid", "scnt": "csrf", "Cookie": "session=1"]))
    }

    func testSRPInitAndCompleteFramesHaveExpectedProtocolFields() throws {
        let publicKey = Data(repeating: 0xA5, count: 256)
        let proof = Data(repeating: 0x5A, count: 32)
        let clientParameters: [String: Any] = ["bootstrap": true, "loc": "en_US"]
        let initFrame = GrandSlamSRPFrame.initial(
            email: "user@example.test", publicKey: publicKey,
            clientParameters: clientParameters)
        let completion = GrandSlamSRPFrame.completion(
            email: "user@example.test", proof: proof, cookie: "challenge-cookie",
            clientParameters: clientParameters)

        let initRequest = try XCTUnwrap(initFrame["Request"] as? [String: Any])
        XCTAssertEqual(initRequest["o"] as? String, "init")
        XCTAssertEqual(initRequest["A2k"] as? Data, publicKey)
        XCTAssertEqual(initRequest["ps"] as? [String], ["s2k", "s2k_fo"])
        XCTAssertEqual((initFrame["Header"] as? [String: String])?["Version"], "1.0.1")

        let completeRequest = try XCTUnwrap(completion["Request"] as? [String: Any])
        XCTAssertEqual(completeRequest["o"] as? String, "complete")
        XCTAssertEqual(completeRequest["M1"] as? Data, proof)
        XCTAssertEqual(completeRequest["c"] as? String, "challenge-cookie")
    }

    func testAuthenticationErrorsMapCodesAndKeepFailoverPolicyNarrow() {
        let invalid = AppleIDAuthenticationError(
            httpStatusCode: 200,
            grandSlamCode: "-22406", reason: nil)
        let anisette = AppleIDAuthenticationError(
            httpStatusCode: 200,
            grandSlamCode: "-80045", reason: nil)
        XCTAssertEqual(invalid.kind, .invalidCredentials)
        XCTAssertFalse(invalid.shouldFailoverAnisetteServer)
        XCTAssertEqual(anisette.kind, .anisetteRejected)
        XCTAssertTrue(anisette.shouldFailoverAnisetteServer)

        let rejectedMachineIdentity = AppleIDAuthenticationError(
            httpStatusCode: 200,
            grandSlamCode: "-29004",
            reason: nil)
        let rejectedClientHeaders = AppleIDAuthenticationError(
            httpStatusCode: 200,
            grandSlamCode: "-20970",
            reason: nil)
        XCTAssertEqual(rejectedMachineIdentity.kind, .anisetteRejected)
        XCTAssertTrue(rejectedMachineIdentity.shouldFailoverAnisetteServer)
        XCTAssertEqual(rejectedClientHeaders.kind, .serverRejected)
        XCTAssertFalse(rejectedClientHeaders.shouldFailoverAnisetteServer)

        let genericAppleFailure = AppleIDAuthenticationError(
            httpStatusCode: 500,
            grandSlamCode: "42",
            reason: nil,
            origin: .appleService)
        let genericEndpointFailure = AppleIDAuthenticationError(
            httpStatusCode: 500,
            grandSlamCode: "42",
            reason: nil,
            origin: .anisetteServer)
        XCTAssertFalse(genericAppleFailure.shouldFailoverAnisetteServer)
        XCTAssertTrue(genericEndpointFailure.shouldFailoverAnisetteServer)
        XCTAssertTrue(invalid.localizedDescription.contains("Apple code -22406"))
    }
}
