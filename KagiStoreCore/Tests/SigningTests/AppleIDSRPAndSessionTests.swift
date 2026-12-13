// Copyright (c) KagiStore. All rights reserved.

import CryptoKit
import Foundation
import XCTest
@testable import Signing

final class AppleIDSRPAndSessionTests: XCTestCase {
    func testSRPVerifierExponentMatchesAppleCoreCryptoDerivation() {
        let salt = Data((0..<16).map { UInt8($0) })
        let passwordKey = Data((32..<64).map { UInt8($0) })

        let exponent = AppleIDSigningService.srpVerifierExponent(salt: salt, passwordKey: passwordKey)

        XCTAssertEqual(
            exponent.map { String(format: "%02x", $0) }.joined(),
            "405b72f6758a2ef38c6fb27e18f7b68098e0cea3f5b9faf14edcf845e38deeac"
        )
    }

    func testPostTwoFactorAppTokenExchangeUsesVerifiedSessionAndSessionKey() throws {
        let previous = [
            "X-Apple-ID-Session-Id": "pre-2fa-session",
            "scnt": "pre-2fa-csrf",
            "Cookie": "session=old; adsid=old"
        ]
        let verified = [
            "x-apple-id-session-id": "verified-session",
            "scnt": "verified-csrf",
            "Cookie": "adsid=verified; session=new"
        ]
        let session = AppleGrandSlamResponse.mergingSessionHeaders(previous, with: verified)
        XCTAssertEqual(session["X-Apple-ID-Session-Id"], "verified-session")
        XCTAssertEqual(session["scnt"], "verified-csrf")
        XCTAssertEqual(session["Cookie"], "adsid=verified; session=new")
        XCTAssertEqual(
            AppleGrandSlamResponse.sessionHeadersOnly(from: session).keys.sorted(),
            ["Cookie", "X-Apple-ID-Session-Id", "scnt"].sorted()
        )

        let key = Data(repeating: 0x42, count: 32)
        let accountID = "12345678"
        let idmsToken = "verified-idms-token"
        let sessionCookie = Data("session-cookie".utf8)
        let payload = GrandSlamAppTokenExchange.requestPayload(
            adsid: accountID,
            idmsToken: idmsToken,
            sessionKey: key,
            sessionCookie: sessionCookie,
            clientParameters: ["machine": "anisette"]
        )
        XCTAssertEqual(payload["app"] as? [String], ["com.apple.gs.xcode.auth"])
        XCTAssertEqual(payload["o"] as? String, "apptokens")
        XCTAssertEqual(payload["u"] as? String, accountID)
        XCTAssertEqual(payload["t"] as? String, idmsToken)
        XCTAssertEqual(payload["c"] as? Data, sessionCookie)
        XCTAssertNotNil(payload["checksum"] as? Data)
        XCTAssertEqual(payload["cpd"] as? [String: String], ["machine": "anisette"])
        let tokenKey = GrandSlamAppTokenExchange.tokenDecryptionKey(sessionKey: key)
        XCTAssertEqual(tokenKey, key)
    }

    func testDecryptedGrandSlamSessionRequiresAndExtractsPostVerificationMaterial() throws {
        let key = Data(repeating: 0x51, count: 32)
        let cookie = Data("session-cookie".utf8)
        let parsed = try AppleIDSigningService.grandSlamSessionMaterial(from: [
            "gsid": "verified-dsid",
            "idmsToken": "verified-idms",
            "sk": key,
            "c": cookie
        ])
        XCTAssertEqual(parsed.adsid, "verified-dsid")
        XCTAssertEqual(parsed.idmsToken, "verified-idms")
        XCTAssertEqual(parsed.sessionKey, key)
        XCTAssertEqual(parsed.sessionCookie, cookie)

        XCTAssertThrowsError(try AppleIDSigningService.grandSlamSessionMaterial(from: ["gsid": "missing-key"]))
    }

    func testSessionMaterialAcceptsNumericAccountIdentifiersAndBase64BinaryFields() throws {
        let key = Data(repeating: 0x61, count: 32)
        let cookie = Data("session-cookie".utf8)

        let parsed = try AppleIDSigningService.grandSlamSessionMaterial(from: [
            "dsid": NSNumber(value: 123_456_789_012),
            "GsIdmsToken": "idms-token",
            "sk": key.base64EncodedString(),
            "c": cookie.base64EncodedString()
        ])

        XCTAssertEqual(parsed.adsid, "123456789012")
        XCTAssertEqual(parsed.sessionKey, key)
        XCTAssertEqual(parsed.sessionCookie, cookie)
    }

    func testSessionMaterialSkipsBlankIdentifiersInFavorOfTheNextCandidate() throws {
        let parsed = try AppleIDSigningService.grandSlamSessionMaterial(from: [
            "adsid": "   ",
            "dsid": " 42 ",
            "GsIdmsToken": "",
            "idmsToken": "idms-token",
            "sk": Data(repeating: 0x62, count: 32),
            "c": Data("cookie".utf8)
        ])

        XCTAssertEqual(parsed.adsid, "42")
        XCTAssertEqual(parsed.idmsToken, "idms-token")
    }

    func testSessionMaterialRejectsUnsafeOrWrongSizedValues() {
        let valid: [String: Any] = [
            "adsid": "12345",
            "GsIdmsToken": "idms-token",
            "sk": Data(repeating: 0x63, count: 32),
            "c": Data("cookie".utf8)
        ]
        let invalidVariants: [(String, Any)] = [
            ("adsid", "123 45"),
            ("adsid", "123\r\nX-Injected: 1"),
            ("sk", Data(repeating: 0x63, count: 31)),
            ("sk", Data(repeating: 0x63, count: 31).base64EncodedString()),
            ("sk", "not base64 at all!"),
            ("c", Data()),
            ("GsIdmsToken", "")
        ]

        XCTAssertNoThrow(try AppleIDSigningService.grandSlamSessionMaterial(from: valid))
        for (field, value) in invalidVariants {
            var payload = valid
            payload[field] = value
            XCTAssertThrowsError(
                try AppleIDSigningService.grandSlamSessionMaterial(from: payload),
                "\(field) must be validated before it is used for the token exchange."
            )
        }
    }

    func testEncryptedSessionPayloadAcceptsDataOrBase64TextOfWholeAESBlocks() async throws {
        let service = AppleIDSigningService()
        let blocks = Data(repeating: 0x07, count: 32)

        let fromData = try await service.encryptedGrandSlamSessionPayload(from: ["spd": blocks])
        let fromText = try await service.encryptedGrandSlamSessionPayload(
            from: ["spd": blocks.base64EncodedString()]
        )

        XCTAssertEqual(fromData, blocks)
        XCTAssertEqual(fromText, blocks)
        for invalid in [Data(repeating: 0x07, count: 24), Data(repeating: 0x07, count: 8), Data()] {
            do {
                _ = try await service.encryptedGrandSlamSessionPayload(from: ["spd": invalid])
                XCTFail("A payload that is not whole AES blocks must be rejected.")
            } catch {
                XCTAssertTrue(error.localizedDescription.contains("encrypted sign-in session"))
            }
        }
    }

    func testSPDPayloadUsesAppleExtraDataHMACLabels() {
        let srpKey = Data(repeating: 0x33, count: 32)
        let material = GrandSlamAppTokenExchange.sessionPayloadDecryptionMaterial(srpKey: srpKey)
        let key = SymmetricKey(data: srpKey)
        XCTAssertEqual(
            material.key,
            Data(HMAC<SHA256>.authenticationCode(for: Data("extra data key:".utf8), using: key))
        )
        XCTAssertEqual(
            material.iv,
            Data(HMAC<SHA256>.authenticationCode(for: Data("extra data iv:".utf8), using: key).prefix(16))
        )
    }

    func testXcodeAppTokenResponseDecryptsWithSPDSessionKeyAndHeaderAAD() throws {
        let key = Data(repeating: 0x42, count: 32)
        let tokenKey = GrandSlamAppTokenExchange.tokenDecryptionKey(sessionKey: key)
        XCTAssertEqual(tokenKey, key)
        let tokenPropertyList: [String: Any] = [
            "t": ["com.apple.gs.xcode.auth": ["token": "verified-xcode-token"]]
        ]
        let plaintext = try PropertyListSerialization.data(
            fromPropertyList: tokenPropertyList,
            format: .xml,
            options: 0
        )
        let aad = Data("XYZ".utf8)
        let nonceBytes = Data(repeating: 0x25, count: 16)
        let nonce = try AES.GCM.Nonce(data: nonceBytes)
        let sealed = try AES.GCM.seal(
            plaintext,
            using: SymmetricKey(data: tokenKey),
            nonce: nonce,
            authenticating: aad
        )
        let encryptedResponse = aad + nonceBytes + sealed.ciphertext + sealed.tag
        let decrypted = try AppleIDSigningService.aesGCMTokenDecrypt(blob: encryptedResponse, key: tokenKey)
        let decoded = try XCTUnwrap(AppleIDSigningService.parseApplePlistOrJSON(decrypted)["t"] as? [String: Any])
        let appToken = try XCTUnwrap(decoded["com.apple.gs.xcode.auth"] as? [String: Any])
        XCTAssertEqual(appToken["token"] as? String, "verified-xcode-token")
    }

    func testXcodeAppTokenResponseDecryptsEnvelopeWithAnyHeaderAndTwelveByteNonce() throws {
        let key = Data(repeating: 0x5A, count: 32)
        let aad = Data([0x00, 0x00, 0x02])
        let nonceBytes = Data(repeating: 0x19, count: 12)
        let nonce = try AES.GCM.Nonce(data: nonceBytes)
        let plaintext = Data("version-two-token".utf8)
        let sealed = try AES.GCM.seal(
            plaintext,
            using: SymmetricKey(data: key),
            nonce: nonce,
            authenticating: aad
        )
        let envelope = aad + nonceBytes + sealed.ciphertext + sealed.tag

        XCTAssertEqual(try AppleIDSigningService.aesGCMTokenDecrypt(blob: envelope, key: key), plaintext)
    }

    func testXcodeAppTokenResponseRejectsAnEnvelopeThatDoesNotAuthenticate() {
        let blob = Data([0x00, 0x00, 0x03]) + Data(repeating: 0, count: 40)
        XCTAssertThrowsError(
            try AppleIDSigningService.aesGCMTokenDecrypt(blob: blob, key: Data(repeating: 1, count: 32))
        ) { error in
            XCTAssertEqual(
                error as? GrandSlamTokenDecryptionError,
                GrandSlamTokenDecryptionError.authenticationFailed(header: "00 00 03", byteCount: 43)
            )
        }
    }

    func testGrandSlamChallengeCapturesSessionHeadersCaseInsensitively() throws {
        let url = try XCTUnwrap(URL(string: "https://gsa.apple.com"))
        let response = try XCTUnwrap(HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: [
                "x-apple-id-session-id": "session-123",
                "scnt": "csrf-456",
                "Set-Cookie": "session=abc; Path=/; Secure",
                "Content-Type": "text/xml"
            ]
        ))

        let headers = AppleGrandSlamResponse.sessionHeaders(from: response)

        XCTAssertEqual(headers["X-Apple-ID-Session-Id"], "session-123")
        XCTAssertEqual(headers["scnt"], "csrf-456")
        XCTAssertEqual(headers["Cookie"], "session=abc")
        XCTAssertNil(headers["Content-Type"])
    }
}
