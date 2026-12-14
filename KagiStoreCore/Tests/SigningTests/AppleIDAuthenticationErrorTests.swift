// Copyright (c) KagiStore. All rights reserved.

import Signing
import XCTest

final class AppleIDAuthenticationErrorTests: XCTestCase {
    func testHTTPFailuresPreserveStatusAndFailOver() {
        for statusCode in [400, 401, 403, 503] {
            let error = AppleIDAuthenticationError(
                httpStatusCode: statusCode,
                grandSlamCode: nil,
                reason: "request rejected"
            )
            XCTAssertEqual(error.httpStatusCode, statusCode)
            XCTAssertNil(error.grandSlamCode)
            XCTAssertEqual(error.kind, .serverRejected)
            XCTAssertTrue(error.shouldFailoverAnisetteServer)
        }
    }

    func testHTTPRejectionPreservesGrandSlamCode() {
        let error = AppleIDAuthenticationError(
            httpStatusCode: 400,
            grandSlamCode: "-27952",
            reason: "Anisette request rejected"
        )
        XCTAssertEqual(error.httpStatusCode, 400)
        XCTAssertEqual(error.grandSlamCode, "-27952")
        XCTAssertEqual(error.kind, .anisetteRejected)
        XCTAssertTrue(error.shouldFailoverAnisetteServer)
    }

    func testAnisetteGrandSlamCodesFailOver() {
        for code in [-27_952, -80_045] {
            let error = AppleIDAuthenticationError(
                httpStatusCode: nil,
                grandSlamCode: String(code),
                reason: "Anisette header rejected"
            )
            XCTAssertEqual(error.grandSlamCode, String(code))
            XCTAssertEqual(error.kind, .anisetteRejected)
            XCTAssertTrue(error.shouldFailoverAnisetteServer)
        }
    }

    func testBadRequestCodeIsPreservedAndFailsOver() {
        let error = AppleIDAuthenticationError(
            httpStatusCode: 400,
            grandSlamCode: "bad_request",
            reason: "bad_request"
        )
        XCTAssertEqual(error.grandSlamCode, "bad_request")
        XCTAssertEqual(error.reason, "bad_request")
        XCTAssertEqual(error.kind, .anisetteRejected)
        XCTAssertTrue(error.shouldFailoverAnisetteServer)
    }

    func testInvalidCredentialsDoNotFailOverAndRetainResponseMetadata() {
        let error = AppleIDAuthenticationError(
            httpStatusCode: 401,
            grandSlamCode: "-22406",
            reason: "invalid credentials"
        )
        XCTAssertEqual(error.kind, .invalidCredentials)
        XCTAssertEqual(error.httpStatusCode, 401)
        XCTAssertEqual(error.grandSlamCode, "-22406")
        XCTAssertTrue(error.localizedDescription.contains("-22406"))
        XCTAssertTrue(error.localizedDescription.contains("invalid credentials"))
        XCTAssertFalse(error.shouldFailoverAnisetteServer)
    }

    func testTwoFactorRequiredDoesNotFailOver() {
        let error = AppleIDAuthenticationError(
            httpStatusCode: nil,
            grandSlamCode: "-20101",
            reason: nil
        )
        XCTAssertEqual(error.kind, .twoFactorRequired)
        XCTAssertTrue(error.localizedDescription.contains("Start a new sign-in"))
        XCTAssertFalse(error.shouldFailoverAnisetteServer)
    }

    func testIncorrectVerificationCodeIsRetriableWithoutServerFailover() {
        let error = AppleIDAuthenticationError(
            httpStatusCode: 200,
            grandSlamCode: "-21669",
            reason: "incorrect verification code"
        )
        XCTAssertEqual(error.kind, .invalidVerificationCode)
        XCTAssertTrue(error.localizedDescription.contains("-21669"))
        XCTAssertFalse(error.shouldFailoverAnisetteServer)
    }
}
