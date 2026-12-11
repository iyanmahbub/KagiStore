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
        XCTAssertFalse(AppleGrandSlamResponse.isTwoFactorChallenge([
            "Status": ["ec": -22406, "au": "secondaryAuth"]
        ]))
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

    func testGrandSlamSessionReusesTheExactAnisetteSnapshot() async throws {
        let snapshot = AnisetteHeaderBundle(
            clientInfo: "server-client-info",
            userAgent: "server-user-agent",
            headers: [
                "X-Apple-I-MD": "otp-once",
                "X-Apple-I-MD-M": "machine-data",
                "X-Apple-I-MD-RINFO": "17106176",
                "X-Mme-Device-Id": "device-id"
            ]
        )
        let refreshProvider = AppleIDSigningService.singleSessionAnisetteProvider(snapshot)

        let srpSnapshot = try await refreshProvider()
        let developerTokenSnapshot = try await refreshProvider()

        XCTAssertEqual(srpSnapshot, snapshot)
        XCTAssertEqual(developerTokenSnapshot, snapshot)
        XCTAssertEqual(developerTokenSnapshot.headers, srpSnapshot.headers)
    }

    func testGrandSlamAppTokenChecksumUsesSessionKeyAndProtocolTranscriptOnce() {
        let key = Data(repeating: 0x42, count: 32)
        let adsid = "12345678"
        let request = GrandSlamAppTokenExchange.requestPayload(
            adsid: adsid,
            idmsToken: "idms-token",
            sessionKey: key,
            sessionCookie: Data("cookie".utf8),
            clientParameters: [:]
        )
        let expected = Data(HMAC<SHA256>.authenticationCode(
            for: Data(("apptokens" + adsid + GrandSlamAppTokenExchange.appIdentifier).utf8),
            using: SymmetricKey(data: key)
        ))
        XCTAssertEqual(request["checksum"] as? Data, expected)
    }

    func testGrandSlamXMLRequestSerializesRequiredClientPayloadFields() throws {
        let anisette = AnisetteHeaderBundle(
            clientInfo: "client-info",
            userAgent: "grand-slam-agent",
            headers: [
                "X-Apple-I-MD": "otp",
                "X-Apple-I-MD-M": "machine-id",
                "X-Apple-I-MD-LU": "local-user",
                "X-Apple-I-MD-RINFO": "routing-info",
                "X-Mme-Device-Id": "device-id",
                "X-Apple-I-Client-Time": "2026-12-07T00:00:00Z",
                "X-Apple-I-TimeZone": "UTC",
                "X-Apple-Locale": "en_US",
                "X-Apple-I-SRL-NO": "0"
            ]
        )
        let cpd = AppleIDSigningService.grandSlamClientParameters(anisette: anisette)
        let payload: [String: Any] = ["Header": ["Version": "1.0.1"], "Request": ["cpd": cpd]]
        let xml = try PropertyListSerialization.data(fromPropertyList: payload, format: .xml, options: 0)
        let decoded = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: xml, format: nil) as? [String: Any]
        )
        let request = try XCTUnwrap(decoded["Request"] as? [String: Any])
        let serializedCPD = try XCTUnwrap(request["cpd"] as? [String: Any])

        XCTAssertEqual(serializedCPD["bootstrap"] as? Bool, true)
        XCTAssertEqual(serializedCPD["icscrec"] as? Bool, true)
        XCTAssertEqual(serializedCPD["pbe"] as? Bool, false)
        XCTAssertEqual(serializedCPD["prkgen"] as? Bool, true)
        XCTAssertEqual(serializedCPD["svct"] as? String, "iCloud")
        XCTAssertEqual(serializedCPD["loc"] as? String, "en_US")
        XCTAssertEqual(serializedCPD["X-Apple-I-MD"] as? String, "otp")
        XCTAssertEqual(serializedCPD["X-Apple-I-MD-M"] as? String, "machine-id")
        XCTAssertEqual(serializedCPD["X-Apple-I-MD-LU"] as? String, "local-user")
        XCTAssertEqual(serializedCPD["X-Apple-I-MD-RINFO"] as? String, "routing-info")
        XCTAssertEqual(serializedCPD["X-Mme-Device-Id"] as? String, "device-id")
        XCTAssertEqual(serializedCPD["X-Apple-I-Client-Time"] as? String, "2026-12-07T00:00:00Z")
        XCTAssertEqual(serializedCPD["X-Apple-I-TimeZone"] as? String, "UTC")
        XCTAssertEqual(serializedCPD["X-Apple-Locale"] as? String, "en_US")
        XCTAssertEqual(serializedCPD["X-Apple-I-SRL-NO"] as? String, "0")
    }

    func testSRPVerifierExponentUsesApplePBKDF2Transcript() {
        let salt = Data("server-salt".utf8)
        let passwordKey = Data("pbkdf2-output".utf8)
        let inner = Data(SHA256.hash(data: Data(":".utf8) + passwordKey))
        let expected = Data(SHA256.hash(data: salt + inner))
        XCTAssertEqual(AppleIDSigningService.srpVerifierExponent(salt: salt, passwordKey: passwordKey), expected)
    }

    func testAppTokenStatusIsValidatedBeforeDecryptingAndRedactsAppleMessage() async {
        let privateText = "do-not-log-idms-token-XYZ"
        let response: [String: Any] = [
            "Status": ["ec": -80045, "em": privateText],
            "et": Data()
        ]

        do {
            _ = try await AppleIDSigningService().xcodeDeveloperToken(
                from: response,
                sessionKey: Data(repeating: 0x42, count: 32)
            )
            XCTFail("A non-zero Apple status must be rejected before token decryption.")
        } catch let error as AppleIDAuthenticationError {
            XCTAssertEqual(error.grandSlamCode, "-80045")
            XCTAssertFalse(error.localizedDescription.contains(privateText))
            XCTAssertTrue(error.localizedDescription.contains("Anisette"))
        } catch {
            XCTFail("Expected a structured Apple status error, got \\(error).")
        }
    }

    func testTwoFactorStatusIsOnlyAllowedForSRPCompleteResponse() async throws {
        let response: [String: Any] = ["Status": ["ec": -20101]]
        let service = AppleIDSigningService()

        try await service.validateGrandSlamResponse(response, requestOperation: "complete")
        do {
            try await service.validateGrandSlamResponse(response, requestOperation: "apptokens")
            XCTFail("The token endpoint must not treat an expired session as a new challenge.")
        } catch let error as AppleIDAuthenticationError {
            XCTAssertEqual(error.grandSlamCode, "-20101")
            XCTAssertEqual(error.kind, .twoFactorRequired)
        }
    }

    func testInvalidTokenKeyAndMalformedEnvelopeFailBeforeCryptoKit() {
        XCTAssertThrowsError(
            try AppleIDSigningService.aesGCMTokenDecrypt(
                blob: Data(repeating: 0, count: 40),
                key: Data(repeating: 0, count: 16)
            )
        )
        XCTAssertThrowsError(
            try AppleIDSigningService.aesGCMTokenDecrypt(
                blob: Data(repeating: 0, count: 35),
                key: Data(repeating: 0, count: 32)
            )
        )
    }

    func testAuthenticationFailureReturnsPlainLanguageActiveSessionError() async {
        var encrypted = Data([0, 0, 1])
        encrypted.append(Data(repeating: 0x25, count: 16))
        encrypted.append(0x42)
        encrypted.append(Data(repeating: 0, count: 16))

        do {
            _ = try await AppleIDSigningService().xcodeDeveloperToken(
                from: ["Status": ["ec": 0], "et": encrypted],
                sessionKey: Data(repeating: 0x42, count: 32)
            )
            XCTFail("An invalid authentication tag must fail.")
        } catch {
            XCTAssertFalse(error.localizedDescription.contains("CryptoKit"))
            XCTAssertTrue(error.localizedDescription.contains("active login session"))
        }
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
