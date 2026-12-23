//
//  AppleIDTwoFactorChallengeTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
@testable import KagiStoreKit

final class AppleIDTwoFactorChallengeTests: XCTestCase {
    private let bag = [
        "auth": "https://gsa.apple.com/auth",
        "phoneNumberVerification": "https://gsa.apple.com/verify/phone",
        "phoneNumberSecurityCode": "https://gsa.apple.com/verify/sms-code",
        "trustedDeviceSecondaryAuth": "https://gsa.apple.com/verify/trusted",
        "validateCode": "https://gsa.apple.com/verify/trusted-code",
    ]
    private let anisette = AnisetteHeaderBundle(
        clientInfo: "client-info", userAgent: "test-agent", headers: ["X-Apple-I-MD": "otp"])

    func testSMSPlanBuildsSafeStartSequenceAndCodeBody() throws {
        let plan = try AppleIDTwoFactorChallenge.plan(
            delivery: .sms,
            urlBag: bag,
            adsid: "account-id",
            idmsToken: "idms-token",
            anisette: anisette,
            sessionHeaders: ["scnt": "csrf", "Authorization": "should-not-forward"])
        XCTAssertEqual(plan.triggerRequests.map(\.httpMethod), ["GET", "PUT"])
        XCTAssertEqual(
            plan.triggerRequests.map { $0.url?.absoluteString },
            [
                bag["auth"], bag["phoneNumberVerification"],
            ])
        XCTAssertEqual(plan.triggerRequests[1].value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(plan.triggerRequests[0].value(forHTTPHeaderField: "Authorization"), nil)
        XCTAssertEqual(plan.triggerRequests[0].value(forHTTPHeaderField: "scnt"), "csrf")
        let sendBody = try XCTUnwrap(plan.triggerRequests[1].httpBody)
        let sendObject = try XCTUnwrap(try JSONSerialization.jsonObject(with: sendBody) as? [String: Any])
        XCTAssertEqual((sendObject["mode"] as? String), "sms")

        let verify = try AppleIDTwoFactorChallenge.verificationRequest(
            delivery: .sms,
            code: " 123456 ",
            adsid: "account-id",
            idmsToken: "idms-token",
            verificationURL: plan.verificationURL,
            anisette: anisette,
            sessionHeaders: plan.sessionHeaders)
        XCTAssertEqual(verify.httpMethod, "POST")
        let codeBody = try XCTUnwrap(verify.httpBody)
        let codeObject = try XCTUnwrap(try JSONSerialization.jsonObject(with: codeBody) as? [String: Any])
        let securityCode = try XCTUnwrap(codeObject["securityCode"] as? [String: String])
        XCTAssertEqual(securityCode["code"], "123456")
    }

    func testTrustedDeviceCodeIsFramedInAppleHeadersWithoutLoggingSurface() throws {
        let plan = try AppleIDTwoFactorChallenge.plan(
            delivery: .trustedDevice,
            urlBag: bag,
            adsid: "account-id",
            idmsToken: "idms-token",
            anisette: anisette,
            sessionHeaders: [:])
        XCTAssertEqual(plan.triggerRequests.count, 1)
        XCTAssertEqual(plan.triggerRequests[0].httpMethod, "GET")

        let request = try AppleIDTwoFactorChallenge.verificationRequest(
            delivery: .trustedDevice,
            code: "654321",
            adsid: "account-id",
            idmsToken: "idms-token",
            verificationURL: plan.verificationURL,
            anisette: anisette,
            sessionHeaders: [:])
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertNil(request.httpBody)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Security-Code"), "654321")
        XCTAssertEqual(
            request.value(forHTTPHeaderField: "X-Apple-HB-Token"),
            Data("account-id:654321".utf8).base64EncodedString())
        XCTAssertEqual(
            request.value(forHTTPHeaderField: "X-Apple-Identity-Token"),
            Data("account-id:idms-token".utf8).base64EncodedString())
    }

    func testNativeChallengeContextUsesAppleCredentialsAndOnlyFramingAllowlistedHeaders() throws {
        let credentials = try AppleIDGrandSlamCredentials(
            accountIdentifier: AppleIDAccountIdentifier(adsid: "apple-account-id"),
            idmsToken: "apple-idms-token",
            sessionKey: Data(repeating: 0x31, count: 32),
            sessionCookie: Data([0x41]))
        let challenge = NativeAppleTwoFactorChallenge(
            email: "user@example.test",
            delivery: .trustedDevice,
            serviceURL: URL(string: "https://gsa.apple.com/grandslam/GsService2")!,
            urlBag: bag,
            anisette: anisette,
            sessionHeaders: ["scnt": "csrf", "Authorization": "relay-bearer-must-not-forward"],
            credentials: credentials)
        let plan = try challenge.requestPlan()
        XCTAssertEqual(
            plan.triggerRequests.first?.value(forHTTPHeaderField: "X-Apple-Identity-Token"),
            Data("apple-account-id:apple-idms-token".utf8).base64EncodedString())
        XCTAssertEqual(plan.triggerRequests.first?.value(forHTTPHeaderField: "scnt"), "csrf")
        XCTAssertNil(plan.triggerRequests.first?.value(forHTTPHeaderField: "Authorization"))
        let verify = try challenge.verificationRequest(code: "135790", verificationURL: plan.verificationURL)
        XCTAssertEqual(verify.value(forHTTPHeaderField: "Security-Code"), "135790")
        XCTAssertNil(verify.value(forHTTPHeaderField: "Authorization"))
    }

    func testInvalidURLsIdentityAndCodeAreRejected() throws {
        var badBag = bag
        badBag["validateCode"] = "https://evil.example.test/callback"
        XCTAssertThrowsError(
            try AppleIDTwoFactorChallenge.plan(
                delivery: .trustedDevice,
                urlBag: badBag,
                adsid: "id",
                idmsToken: "token",
                anisette: anisette,
                sessionHeaders: [:]))

        XCTAssertThrowsError(
            try AppleIDTwoFactorChallenge.plan(
                delivery: .sms,
                urlBag: bag,
                adsid: "bad\r\nheader",
                idmsToken: "token",
                anisette: anisette,
                sessionHeaders: [:]))

        let plan = try AppleIDTwoFactorChallenge.plan(
            delivery: .sms,
            urlBag: bag,
            adsid: "id",
            idmsToken: "token",
            anisette: anisette,
            sessionHeaders: [:])
        XCTAssertThrowsError(
            try AppleIDTwoFactorChallenge.verificationRequest(
                delivery: .sms,
                code: "12345\n",
                adsid: "id",
                idmsToken: "token",
                verificationURL: plan.verificationURL,
                anisette: anisette,
                sessionHeaders: [:]))
    }
}
