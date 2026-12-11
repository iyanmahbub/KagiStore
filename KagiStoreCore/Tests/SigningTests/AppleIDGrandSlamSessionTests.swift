// Copyright (c) KagiStore. All rights reserved.

import CryptoKit
import Foundation
import XCTest
@testable import Signing

final class AppleIDGrandSlamSessionTests: XCTestCase {
    func testTwoFactorChallengeStatusesAreDistinguishedFromAuthenticationFailure() {
        XCTAssertTrue(AppleGrandSlamResponse.isTwoFactorChallenge(["Status": ["ec": -20101]]))
        XCTAssertTrue(AppleGrandSlamResponse.isTwoFactorChallenge(["Status": ["au": "trustedDeviceSecondaryAuth"]]))
        XCTAssertTrue(AppleGrandSlamResponse.isTwoFactorChallenge(["au": "secondaryAuth"]))
        let verifiedHeaders = [
            "X-Apple-ID-Session-Id": "session-b",
            "scnt": "csrf-b",
            "Cookie": "adsid=verified"
        ]
        XCTAssertFalse(AppleGrandSlamResponse.isTwoFactorChallenge(["Status": ["ec": -22416]]))
        XCTAssertTrue(AppleGrandSlamResponse.isPostVerificationContinuation(
            ["Status": ["ec": -22416]], sessionHeaders: verifiedHeaders
        ))
        XCTAssertFalse(AppleGrandSlamResponse.isPostVerificationContinuation(
            ["Status": ["ec": -22416]], sessionHeaders: [:]
        ))
        XCTAssertFalse(AppleGrandSlamResponse.isPostVerificationContinuation(
            ["Status": ["ec": 0]], sessionHeaders: verifiedHeaders
        ))
        XCTAssertFalse(AppleGrandSlamResponse.isTwoFactorChallenge(["Status": ["ec": 0]]))
    }

    func testPostVerificationServerFailureIsTerminalAndDoesNotBecomeAnotherChallenge() {
        let serverError = AppleIDAuthenticationError(
            httpStatusCode: 200,
            grandSlamCode: "-22416",
            reason: "session continuation rejected"
        )
        let continuationError = AppleIDPostVerificationError(
            stage: "GrandSlam token exchange",
            underlying: serverError
        )

        XCTAssertFalse(AppleGrandSlamResponse.isTwoFactorChallenge(["Status": ["ec": -22416]]))
        XCTAssertFalse(AnisetteServerCircuitBreaker.isCircuitBreakingFailure(continuationError))
        let description = continuationError.errorDescription ?? ""
        XCTAssertTrue(description.contains("verification completed"))
        XCTAssertTrue(description.contains("avoid repeating two-factor"))
        XCTAssertTrue(description.contains("-22416"))
    }

    func testSessionHeaderExtractionAndMergePreservesVerifiedCookie() throws {
        let url = try XCTUnwrap(URL(string: "https://gsa.apple.com/grandslam/GsService2"))
        let challenge = try XCTUnwrap(HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: [
                "X-Apple-ID-Session-Id": "session-a",
                "scnt": "csrf-a",
                "Set-Cookie": "adsid=old; Path=/; Secure"
            ]
        ))
        let verified = try XCTUnwrap(HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: [
                "x-apple-id-session-id": "session-b",
                "scnt": "csrf-b",
                "Set-Cookie": "adsid=verified; Path=/; Secure; HttpOnly"
            ]
        ))
        let merged = AppleGrandSlamResponse.merging(
            AppleGrandSlamResponse.sessionHeaders(from: challenge),
            with: AppleGrandSlamResponse.sessionHeaders(from: verified)
        )
        XCTAssertEqual(merged["X-Apple-ID-Session-Id"], "session-b")
        XCTAssertEqual(merged["scnt"], "csrf-b")
        XCTAssertEqual(merged["Cookie"], "adsid=verified")
    }

    func testSRPVerifierExponentUsesApplePBKDF2Transcript() {
        let salt = Data("server-salt".utf8)
        let passwordKey = Data("pbkdf2-output".utf8)
        let inner = Data(SHA256.hash(data: Data(":".utf8) + passwordKey))
        let expected = Data(SHA256.hash(data: salt + inner))
        XCTAssertEqual(AppleIDSigningService.srpVerifierExponent(salt: salt, passwordKey: passwordKey), expected)
    }

    func testDecryptedSPDExtractsVerifiedSessionAndAppTokenInputs() throws {
        let key = Data(repeating: 0x42, count: 32)
        let cookie = Data("session-cookie".utf8)
        let session = try AppleIDSigningService.grandSlamSessionMaterial(from: [
            "gsid": "verified-dsid",
            "idmsToken": "verified-idms-token",
            "sk": key,
            "c": cookie
        ])
        XCTAssertEqual(session.adsid, "verified-dsid")
        XCTAssertEqual(session.idmsToken, "verified-idms-token")
        XCTAssertEqual(session.sessionKey, key)
        XCTAssertEqual(session.sessionCookie, cookie)
        let anisetteHeaders = ["X-Apple-I-MD": "machine-otp", "X-Apple-I-MD-M": "machine-id"]
        let appTokenRequest = GrandSlamAppTokenExchange.requestPayload(
            adsid: session.adsid,
            idmsToken: session.idmsToken,
            sessionKey: session.sessionKey,
            sessionCookie: session.sessionCookie,
            clientParameters: anisetteHeaders
        )
        XCTAssertEqual(appTokenRequest["u"] as? String, "verified-dsid")
        XCTAssertEqual(appTokenRequest["t"] as? String, "verified-idms-token")
        XCTAssertEqual(appTokenRequest["c"] as? Data, cookie)
        XCTAssertEqual((appTokenRequest["cpd"] as? [String: String])?["X-Apple-I-MD"], "machine-otp")
        XCTAssertThrowsError(try AppleIDSigningService.grandSlamSessionMaterial(from: ["adsid": "incomplete"]))
    }
}
