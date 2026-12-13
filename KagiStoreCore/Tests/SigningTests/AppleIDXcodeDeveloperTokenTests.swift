// Copyright (c) KagiStore. All rights reserved.

import CryptoKit
import Foundation
import XCTest
@testable import Signing

final class AppleIDXcodeDeveloperTokenTests: XCTestCase {
    func testXcodeTokenResponseParsingAndActiveSessionKeyValidation() async throws {
        let spdSessionKey = Data(repeating: 0x42, count: 32)
        let session = try AppleIDSigningService.grandSlamSessionMaterial(from: [
            "gsid": "12345678",
            "GsIdmsToken": "idms-token",
            "sk": spdSessionKey,
            "c": Data("session-cookie".utf8)
        ])
        let encryptedToken = try encryptedXcodeToken("verified-xcode-token", key: session.sessionKey)
        let response: [String: Any] = [
            "Response": [
                "Status": ["ec": 0],
                "et": encryptedToken.base64EncodedString()
            ]
        ]

        let token = try await AppleIDSigningService().xcodeDeveloperToken(
            from: response,
            sessionKey: session.sessionKey
        )
        XCTAssertEqual(token, "verified-xcode-token")

        do {
            _ = try await AppleIDSigningService().xcodeDeveloperToken(
                from: response,
                sessionKey: Data(repeating: 0x24, count: 32)
            )
            XCTFail("A token encrypted for another GrandSlam session must be rejected.")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("active login session"))
        }
    }

    func testXcodeTokenResponseRejectsInvalidSessionKeyLength() async throws {
        let key = Data(repeating: 0x42, count: 32)
        let encryptedToken = try encryptedXcodeToken("token", key: key)
        let response: [String: Any] = ["Status": ["ec": 0], "et": encryptedToken]

        do {
            _ = try await AppleIDSigningService().xcodeDeveloperToken(
                from: response,
                sessionKey: Data(repeating: 0x42, count: 31)
            )
            XCTFail("The Xcode token exchange requires the 32-byte session key from decrypted SPD.")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("decryption parameters"))
        }
    }

    func testXcodeDeveloperProfilePreservesTheSessionMachineHeaderSnapshot() {
        let machineHeaders = [
            "X-Apple-I-MD": "one-time-password",
            "X-Apple-I-MD-M": "machine-data",
            "X-Apple-I-MD-RINFO": "17106176",
            "X-Apple-I-MD-LU": "local-user",
            "X-Mme-Device-Id": "device-id",
            "X-Apple-I-Client-Time": "2026-12-07T12:00:00Z"
        ]
        let snapshot = AnisetteHeaderBundle(
            clientInfo: "original-client-info",
            userAgent: "original-user-agent",
            headers: machineHeaders
        )

        let developerProfile = GrandSlamAppTokenExchange.developerServiceAnisette(from: snapshot)
        let headers = GrandSlamAppTokenExchange.requestHeaders(
            anisette: developerProfile,
            sessionHeaders: [:]
        )

        XCTAssertEqual(developerProfile, snapshot, "The token exchange must reuse the session snapshot unchanged.")
        for (name, value) in machineHeaders {
            XCTAssertEqual(headers[name], value, "The session Anisette field \(name) must not change.")
        }
        XCTAssertEqual(headers["X-MMe-Client-Info"], "original-client-info")
        XCTAssertEqual(headers["User-Agent"], "original-user-agent")
        XCTAssertEqual(headers["X-Apple-App-Info"], "com.apple.gs.xcode.auth")

        let portalHeaders = GrandSlamAppTokenExchange.developerPortalHeaders(
            anisette: snapshot,
            adsid: "  AbC-123  ",
            xcodeToken: "opaque-token+/=="
        )
        XCTAssertEqual(portalHeaders["X-Apple-I-Identity-Id"], "AbC-123")
        XCTAssertEqual(portalHeaders["X-Apple-GS-Token"], "opaque-token+/==")
        XCTAssertEqual(portalHeaders["X-MMe-Client-Info"], "original-client-info")
        XCTAssertEqual(portalHeaders["User-Agent"], "original-user-agent")
        for (name, value) in machineHeaders {
            XCTAssertEqual(portalHeaders[name], value, "The session Anisette field \(name) must not change.")
        }
    }

    func testBlankClientMetadataFallsBackToTheGeneratorDefaults() {
        let snapshot = AnisetteHeaderBundle(
            clientInfo: "  ",
            userAgent: "",
            headers: ["X-Apple-I-MD": "one-time-password"]
        )

        let developerProfile = GrandSlamAppTokenExchange.developerServiceAnisette(from: snapshot)

        XCTAssertEqual(developerProfile.clientInfo, AnisetteGenerator.fallbackClientInfo)
        XCTAssertEqual(developerProfile.userAgent, AnisetteGenerator.fallbackUserAgent)
        XCTAssertEqual(developerProfile.headers, snapshot.headers)
    }

    func testSessionADSIDDropsOuterWhitespaceWithoutChangingCase() throws {
        let sessionKey = Data(repeating: 0x42, count: 32)
        let material = try AppleIDSigningService.grandSlamSessionMaterial(from: [
            "adsid": "  AbC-123  ",
            "GsIdmsToken": "idms-token",
            "sk": sessionKey,
            "c": Data("session-cookie".utf8)
        ])

        XCTAssertEqual(material.adsid, "AbC-123")
        let payload = GrandSlamAppTokenExchange.requestPayload(
            adsid: material.adsid,
            idmsToken: material.idmsToken,
            sessionKey: material.sessionKey,
            sessionCookie: material.sessionCookie,
            clientParameters: [:]
        )
        XCTAssertEqual(payload["u"] as? String, "AbC-123")
        let expectedChecksum = Data(HMAC<SHA256>.authenticationCode(
            for: Data(("apptokensAbC-123com.apple.gs.xcode.auth").utf8),
            using: SymmetricKey(data: sessionKey)
        ))
        XCTAssertEqual(payload["checksum"] as? Data, expectedChecksum)
    }

    private func encryptedXcodeToken(_ token: String, key: Data) throws -> Data {
        let payload: [String: Any] = [
            "t": ["com.apple.gs.xcode.auth": ["token": token]]
        ]
        let plaintext = try PropertyListSerialization.data(
            fromPropertyList: payload,
            format: .xml,
            options: 0
        )
        let aad = Data([0x00, 0x00, 0x01])
        let nonceBytes = Data(repeating: 0x25, count: 16)
        let nonce = try AES.GCM.Nonce(data: nonceBytes)
        let sealed = try AES.GCM.seal(
            plaintext,
            using: SymmetricKey(data: key),
            nonce: nonce,
            authenticating: aad
        )
        return aad + nonceBytes + sealed.ciphertext + sealed.tag
    }
}
