// Copyright (c) KagiStore. All rights reserved.

import Foundation
import XCTest
@testable import Signing

final class AppleIDGrandSlamStatusTests: XCTestCase {
    func testRejectionKeepsTheExactStatusCodeAndAReadableAppleMessage() async {
        let response: [String: Any] = [
            "Status": ["ec": -22406, "em": "Your account information is incorrect."]
        ]

        do {
            try await AppleIDSigningService().validateGrandSlamResponse(response, requestOperation: "init")
            XCTFail("A non-zero Apple status must be rejected.")
        } catch let error as AppleIDAuthenticationError {
            XCTAssertEqual(error.grandSlamCode, "-22406")
            XCTAssertEqual(error.kind, .invalidCredentials)
            let description = error.localizedDescription
            XCTAssertTrue(description.contains("Apple code -22406"))
            XCTAssertTrue(description.contains("Your account information is incorrect."))
        } catch {
            XCTFail("Expected a structured Apple status error, got \(error).")
        }
    }

    func testRejectionRedactsAccountAndTokenLikeWordsFromAppleMessages() async {
        let response: [String: Any] = [
            "Status": [
                "ec": NSNumber(value: -20209),
                "em": "The Apple ID person@example.com is locked, session AbCdEf0123456789AbCdEf0123456789."
            ]
        ]

        do {
            try await AppleIDSigningService().validateGrandSlamResponse(response, requestOperation: "init")
            XCTFail("A non-zero Apple status must be rejected.")
        } catch let error as AppleIDAuthenticationError {
            XCTAssertEqual(error.grandSlamCode, "-20209")
            XCTAssertEqual(error.kind, .accountLocked)
            let description = error.localizedDescription
            XCTAssertFalse(description.contains("person@example.com"))
            XCTAssertFalse(description.contains("AbCdEf0123456789"))
            XCTAssertTrue(description.contains("is locked"))
            XCTAssertTrue(description.contains("[redacted]"))
        } catch {
            XCTFail("Expected a structured Apple status error, got \(error).")
        }
    }

    func testSanitizedMessageCollapsesControlCharactersAndCapsLength() throws {
        let collapsed = try XCTUnwrap(AppleGrandSlamResponse.sanitizedServerMessage("First line\nSecond\tline\u{7}!"))
        XCTAssertEqual(collapsed, "First line Second line !")

        let long = Array(repeating: "word", count: 100).joined(separator: " ")
        let capped = try XCTUnwrap(AppleGrandSlamResponse.sanitizedServerMessage(long, limit: 40))
        XCTAssertLessThanOrEqual(capped.count, 41)
        XCTAssertTrue(capped.hasSuffix("…"))

        let numeric = try XCTUnwrap(AppleGrandSlamResponse.sanitizedServerMessage("Account 123456789012 is disabled."))
        XCTAssertEqual(numeric, "Account [redacted] is disabled.")
    }

    func testSanitizedMessageIsNilWhenNothingReadableRemains() {
        XCTAssertNil(AppleGrandSlamResponse.sanitizedServerMessage(nil))
        XCTAssertNil(AppleGrandSlamResponse.sanitizedServerMessage("   \n\t "))
        XCTAssertNil(AppleGrandSlamResponse.sanitizedServerMessage("do-not-log-idms-token-XYZ"))
        XCTAssertNil(AppleGrandSlamResponse.sanitizedServerMessage("person@example.com."))
    }

    func testHTTPOnlyRejectionDoesNotInventAGrandSlamCode() async {
        do {
            try await AppleIDSigningService().validateGrandSlamResponse(
                [:],
                requestOperation: "init",
                httpStatusCode: 503
            )
            XCTFail("A non-2xx response must be rejected.")
        } catch let error as AppleIDAuthenticationError {
            XCTAssertEqual(error.httpStatusCode, 503)
            XCTAssertNil(error.grandSlamCode)
            XCTAssertEqual(error.kind, .serverRejected)
        } catch {
            XCTFail("Expected a structured Apple status error, got \(error).")
        }
    }

    func testStatusCodesMapToActionableKindsAndFailoverPolicy() {
        let expectations: [(code: String, kind: AppleIDAuthenticationError.Kind, failsOver: Bool)] = [
            ("-22406", .invalidCredentials, false),
            ("-21669", .invalidVerificationCode, false),
            ("-22421", .invalidVerificationCode, false),
            ("-20209", .accountLocked, false),
            ("-20751", .accountLocked, false),
            ("-22410", .rateLimited, false),
            ("-22411", .rateLimited, false),
            ("-21668", .rateLimited, false),
            ("-20102", .rateLimited, false),
            ("-80045", .anisetteRejected, true),
            ("-80046", .anisetteRejected, true),
            ("-45061", .anisetteRejected, true),
            ("-1", .serverRejected, true)
        ]

        for expectation in expectations {
            let error = AppleIDAuthenticationError(
                httpStatusCode: 200,
                grandSlamCode: expectation.code,
                reason: nil
            )
            XCTAssertEqual(error.kind, expectation.kind, "ec \(expectation.code)")
            XCTAssertEqual(error.shouldFailoverAnisetteServer, expectation.failsOver, "ec \(expectation.code)")
            XCTAssertTrue(error.localizedDescription.contains(expectation.code))
        }
    }

    func testEveryDocumentedStatusCodeHasATailoredPlainLanguageReason() {
        let generic = AppleGrandSlamResponse.safeStatusReason(for: nil)
        for code in ["-22406", "-21669", "-22421", "-20101", "-20209", "-20751", "-22410", "-22411",
                     "-21668", "-20102", "-45061", "-80045", "-80046", "-27952", "bad_request"] {
            XCTAssertNotEqual(AppleGrandSlamResponse.safeStatusReason(for: code), generic, "ec \(code)")
        }
    }

    func testRejectedVerificationCodeReportsTheSMSServiceError() throws {
        let body = try JSONSerialization.data(withJSONObject: [
            "service_errors": [["code": "-21669", "message": "Incorrect verification code."]],
            "hasError": true
        ] as [String: Any])

        let details = AppleGrandSlamResponse.verificationRejectionDetails(body: body, httpStatusCode: 400)

        XCTAssertEqual(details, "HTTP 400: code -21669: Incorrect verification code.")
    }

    func testRejectedVerificationCodeReportsAPropertyListStatus() throws {
        let body = try PropertyListSerialization.data(
            fromPropertyList: ["ec": -21669, "em": "Incorrect verification code."] as [String: Any],
            format: .xml,
            options: 0
        )

        let details = AppleGrandSlamResponse.verificationRejectionDetails(body: body, httpStatusCode: 401)

        XCTAssertEqual(details, "HTTP 401: code -21669: Incorrect verification code.")
    }

    func testRejectedVerificationCodeFallsBackToTheHTTPStatusAndHidesSensitiveText() {
        XCTAssertEqual(
            AppleGrandSlamResponse.verificationRejectionDetails(body: Data(), httpStatusCode: 503),
            "HTTP 503"
        )

        let body = Data("{\"message\":\"person@example.com was rejected\"}".utf8)
        let details = AppleGrandSlamResponse.verificationRejectionDetails(body: body, httpStatusCode: 403)

        XCTAssertFalse(details.contains("person@example.com"))
        XCTAssertTrue(details.hasPrefix("HTTP 403"))
        XCTAssertTrue(details.contains("was rejected"))
    }

    func testRejectedCodeMessageKeepsTheUserFacingSummaryFirst() {
        let message = AppleIDSigningService.rejectedCodeMessage(
            "Incorrect SMS verification code.",
            body: Data(),
            statusCode: 400
        )

        XCTAssertEqual(message, "Incorrect SMS verification code. (HTTP 400)")
    }
}
