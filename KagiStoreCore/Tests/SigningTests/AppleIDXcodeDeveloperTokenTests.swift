// Copyright (c) KagiStore. All rights reserved.

import CryptoKit
import Foundation
import Storage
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

    // MARK: - Envelope header

    func testTokenEnvelopeWithTheHeaderAppleSendsIsAcceptedAndOtherHeadersAreNotRefused() async throws {
        let key = Data(repeating: 0x42, count: 32)
        let headers = [Data("XYZ".utf8), Data([0x00, 0x00, 0x01]), Data([0x00, 0x00, 0x02]), Data([0x07, 0x08, 0x09])]

        for header in headers {
            let response: [String: Any] = [
                "Status": ["ec": 0],
                "et": try encryptedXcodeToken("verified-xcode-token", key: key, header: header)
            ]
            let token = try await AppleIDSigningService().xcodeDeveloperToken(from: response, sessionKey: key)
            XCTAssertEqual(token, "verified-xcode-token")
        }
    }

    // MARK: - Failure stages keep Apple's status

    func testMissingEncryptedTokenNamesTheFieldsAppleSent() async {
        let response: [String: Any] = ["Status": ["ec": 0, "em": ""], "Header": ["Version": "1.0.1"]]
        let key = Data(repeating: 0x42, count: 32)

        let failure = await tokenFailure(response, sessionKey: key, stage: "encrypted-token-missing")

        XCTAssertEqual(
            failure.message,
            "Apple did not return an encrypted Xcode developer token. Sign in again. "
                + "(Apple code 0: the response has no usable encrypted token (et is absent))"
        )
        XCTAssertEqual(failure.event?.severity, .error)
        XCTAssertEqual(failure.event?.errorCode, "0")
        XCTAssertEqual(failure.event?.state["ec"], "0")
        XCTAssertEqual(failure.event?.state["fields"], "Header, Status")
        XCTAssertTrue(failure.event?.humanSummary.contains("Apple ec 0, em none; fields: Header, Status") == true)
    }

    func testResponseKeysCoverTheRootAndTheUnwrappedReply() async {
        let response: [String: Any] = ["Status": ["ec": 0], "et": 7]
        let key = Data(repeating: 0x42, count: 32)

        let failure = await tokenFailure(
            response,
            sessionKey: key,
            rootFields: ["Response"],
            stage: "encrypted-token-missing"
        )

        XCTAssertTrue(failure.message.hasSuffix("(et is a number))"), failure.message)
        XCTAssertEqual(failure.event?.state["fields"], "Response")
        XCTAssertEqual(failure.event?.state["responseFields"], "Status, et")
        XCTAssertTrue(failure.event?.humanSummary.contains("fields: Response; Response fields: Status, et") == true)
    }

    func testApplesNonZeroStatusIsLoggedAndSurfacedInsteadOfAGenericMessage() async {
        let response: [String: Any] = [
            "Status": ["ec": -22406, "em": "Your account is locked"],
            "et": Data()
        ]

        do {
            _ = try await AppleIDSigningService().xcodeDeveloperToken(
                from: response,
                sessionKey: Data(repeating: 0x42, count: 32)
            )
            XCTFail("A non-zero Apple status must be rejected.")
        } catch let error as AppleIDAuthenticationError {
            XCTAssertEqual(error.grandSlamCode, "-22406")
            XCTAssertTrue(error.localizedDescription.contains("-22406"), error.localizedDescription)
            XCTAssertTrue(error.localizedDescription.contains("Your account is locked"), error.localizedDescription)
        } catch {
            XCTFail("Expected Apple's own status error, got \(error).")
        }

        let event = await DiagnosticLogger.shared.snapshot().last {
            $0.operation == "grand-slam-apptokens" && $0.stage == "status-rejected"
        }
        XCTAssertEqual(event?.errorCode, "-22406")
        XCTAssertEqual(event?.state["grandSlamCode"], "-22406")
        XCTAssertEqual(event?.state["em"], "Your account is locked")
        XCTAssertEqual(event?.state["fields"], "Status, et")
        XCTAssertTrue(
            event?.humanSummary.contains("Apple ec -22406, em Your account is locked; fields: Status, et") == true
        )
    }

    func testSessionMismatchReportsTheEnvelopeHeaderAndSize() async throws {
        let key = Data(repeating: 0x42, count: 32)
        let blob = try encryptedXcodeToken("secret-xcode-token", key: key)
        let response: [String: Any] = ["Status": ["ec": 0], "et": blob]

        let failure = await tokenFailure(
            response,
            sessionKey: Data(repeating: 0x24, count: 32),
            stage: "token-authentication-failed"
        )

        XCTAssertTrue(failure.message.contains("did not match the active login session"), failure.message)
        XCTAssertTrue(
            failure.message.hasSuffix(
                "(Apple code 0: the encrypted token failed authentication "
                    + "(envelope header 58 59 5a, \(blob.count) bytes))"
            ),
            failure.message
        )
        XCTAssertEqual(failure.event?.state["encryptedBlobByteCount"], String(blob.count))
        XCTAssertEqual(failure.event?.state["keyByteCount"], "32")
        XCTAssertFalse(failure.message.contains("secret-xcode-token"))
    }

    func testInvalidDecryptionParametersReportTheSessionKeySize() async throws {
        let blob = try encryptedXcodeToken("token", key: Data(repeating: 0x42, count: 32))
        let response: [String: Any] = ["Status": ["ec": 0], "et": blob]

        let failure = await tokenFailure(
            response,
            sessionKey: Data(repeating: 0x42, count: 31),
            stage: "decryption-parameters-invalid"
        )

        XCTAssertTrue(failure.message.contains("decryption parameters"), failure.message)
        XCTAssertTrue(
            failure.message.hasSuffix("(Apple code 0: the session key is 31 bytes instead of 32)"),
            failure.message
        )
        XCTAssertEqual(failure.event?.state["keyByteCount"], "31")
    }

    func testTruncatedEncryptedTokenReportsItsSize() async {
        let response: [String: Any] = ["Status": ["ec": 0], "et": Data(repeating: 0x01, count: 20)]

        let failure = await tokenFailure(
            response,
            sessionKey: Data(repeating: 0x42, count: 32),
            stage: "decryption-parameters-invalid"
        )

        XCTAssertTrue(
            failure.message.hasSuffix("(Apple code 0: the encrypted token is only 20 bytes)"),
            failure.message
        )
    }

    func testUnreadableDecryptedPayloadIsReportedWithItsSize() async throws {
        let key = Data(repeating: 0x42, count: 32)
        let unreadable = Data(repeating: 0xFF, count: 40)
        let response: [String: Any] = ["Status": ["ec": 0], "et": try sealed(unreadable, key: key)]

        let failure = await tokenFailure(response, sessionKey: key, stage: "decrypted-payload-unreadable")

        XCTAssertTrue(failure.message.contains("could not be read"), failure.message)
        XCTAssertTrue(
            failure.message.hasSuffix(
                "(Apple code 0: the decrypted payload is neither a property list nor JSON (40 bytes))"
            ),
            failure.message
        )
    }

    func testDecryptedPayloadWithoutTheTokenListsItsFieldsAndStatusCode() async throws {
        let key = Data(repeating: 0x42, count: 32)
        let decrypted: [String: Any] = ["status-code": 401, "t": [String: Any]()]
        let response: [String: Any] = ["Status": ["ec": 0], "et": try sealed(try propertyListData(decrypted), key: key)]

        let failure = await tokenFailure(response, sessionKey: key, stage: "decrypted-token-missing")

        XCTAssertTrue(failure.message.contains("did not contain the Xcode developer token"), failure.message)
        XCTAssertTrue(
            failure.message.hasSuffix(
                "(Apple code 0: the decrypted payload has no token for com.apple.gs.xcode.auth "
                    + "(decrypted fields: status-code, t; token groups: none; status-code 401))"
            ),
            failure.message
        )
        XCTAssertEqual(failure.event?.errorCode, "0")
    }

    func testDecryptedStatusFromAppleReplacesTheOuterStatusInTheSurfacedError() async throws {
        let key = Data(repeating: 0x42, count: 32)
        let decrypted: [String: Any] = ["Status": ["ec": -45061, "em": "Machine not provisioned"]]
        let response: [String: Any] = ["Status": ["ec": 0], "et": try sealed(try propertyListData(decrypted), key: key)]

        let failure = await tokenFailure(response, sessionKey: key, stage: "decrypted-token-missing")

        XCTAssertTrue(
            failure.message.contains("(Apple code -45061: Machine not provisioned)"),
            failure.message
        )
        XCTAssertEqual(failure.event?.errorCode, "-45061")
        XCTAssertEqual(failure.event?.state["em"], "Machine not provisioned")
    }

    private func encryptedXcodeToken(_ token: String, key: Data, header: Data = Data("XYZ".utf8)) throws -> Data {
        let payload: [String: Any] = [
            "t": ["com.apple.gs.xcode.auth": ["token": token]]
        ]
        return try sealed(try propertyListData(payload), key: key, header: header)
    }

    private func propertyListData(_ payload: [String: Any]) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: payload, format: .xml, options: 0)
    }

    private func sealed(_ plaintext: Data, key: Data, header: Data = Data("XYZ".utf8)) throws -> Data {
        let nonceBytes = Data(repeating: 0x25, count: 16)
        let nonce = try AES.GCM.Nonce(data: nonceBytes)
        let box = try AES.GCM.seal(
            plaintext,
            using: SymmetricKey(data: key),
            nonce: nonce,
            authenticating: header
        )
        return header + nonceBytes + box.ciphertext + box.tag
    }

    /// Runs the token validation, expecting it to fail, and returns the surfaced text and the log event.
    private func tokenFailure(
        _ response: [String: Any],
        sessionKey: Data,
        rootFields: [String]? = nil,
        stage: String
    ) async -> (message: String, event: DiagnosticEvent?) {
        var message = ""
        do {
            _ = try await AppleIDSigningService().xcodeDeveloperToken(
                from: response,
                sessionKey: sessionKey,
                rootFields: rootFields
            )
            XCTFail("The token response must be rejected at stage \(stage).")
        } catch {
            message = error.localizedDescription
        }
        let event = await DiagnosticLogger.shared.snapshot().last {
            $0.operation == "xcode-token-exchange" && $0.stage == stage
        }
        return (message, event)
    }
}
