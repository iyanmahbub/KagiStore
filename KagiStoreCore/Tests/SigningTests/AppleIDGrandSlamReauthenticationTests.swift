// Copyright (c) KagiStore. All rights reserved.

import CommonCrypto
import CryptoKit
import Foundation
import XCTest
@testable import Signing

final class AppleIDGrandSlamReauthenticationTests: XCTestCase {
    private let verifiedHeaders = [
        "X-Apple-ID-Session-Id": "session-verified",
        "scnt": "csrf-verified",
        "Cookie": "adsid=verified"
    ]

    func testAuthenticatedSessionVerifiesTheServerProofAndDecryptsTheSessionPayload() async throws {
        let session = try await AppleIDSigningService().authenticatedSession(
            from: GrandSlamExchangeFixture.exchange(),
            completedTwoFactor: false
        )

        XCTAssertEqual(session.material.adsid, GrandSlamExchangeFixture.adsid)
        XCTAssertEqual(session.material.idmsToken, GrandSlamExchangeFixture.idmsToken)
        XCTAssertEqual(session.material.sessionKey, GrandSlamExchangeFixture.sessionKey)
        XCTAssertEqual(session.material.sessionCookie, GrandSlamExchangeFixture.sessionCookie)
        XCTAssertFalse(session.completedTwoFactor)
    }

    func testAuthenticatedSessionRejectsAMissingOrWrongServerProof() async throws {
        let service = AppleIDSigningService()
        let cases: [(proof: GrandSlamExchangeFixture.Proof, expected: String)] = [
            (.missing, "missing"),
            (.wrong, "invalid")
        ]

        for testCase in cases {
            do {
                _ = try await service.authenticatedSession(
                    from: GrandSlamExchangeFixture.exchange(proof: testCase.proof),
                    completedTwoFactor: false
                )
                XCTFail("The SRP server proof must be verified before the session is trusted.")
            } catch {
                XCTAssertTrue(error.localizedDescription.contains(testCase.expected), "\(error)")
            }
        }
    }

    func testServerProofIsSkippedOnlyForAVerifiedPostVerificationContinuation() async throws {
        let service = AppleIDSigningService()
        let continuation: [String: Any] = ["ec": -22416]

        let session = try await service.authenticatedSession(
            from: GrandSlamExchangeFixture.exchange(
                status: continuation,
                proof: .missing,
                sessionHeaders: verifiedHeaders
            ),
            completedTwoFactor: true
        )
        XCTAssertTrue(session.completedTwoFactor)
        XCTAssertEqual(session.sessionHeaders, verifiedHeaders)

        do {
            _ = try await service.authenticatedSession(
                from: GrandSlamExchangeFixture.exchange(status: continuation, proof: .missing),
                completedTwoFactor: true
            )
            XCTFail("Without verified session headers the response is not a continuation.")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("missing"), "\(error)")
        }
    }

    func testReauthenticationReusesTheSnapshotAndTheVerifiedSessionHeaders() async throws {
        var captured: GrandSlamSRPRequest?
        let original = try GrandSlamExchangeFixture.request(sessionHeaders: ["scnt": "stale"])

        let session = try await AppleIDSigningService().reauthenticatedSession(
            request: original,
            verifiedHeaders: verifiedHeaders
        ) { next in
            captured = next
            return try GrandSlamExchangeFixture.exchange(sessionHeaders: next.sessionHeaders)
        }

        let reauthenticated = try XCTUnwrap(session)
        XCTAssertTrue(reauthenticated.completedTwoFactor)
        XCTAssertEqual(reauthenticated.material.adsid, GrandSlamExchangeFixture.adsid)
        XCTAssertEqual(captured?.sessionHeaders, verifiedHeaders)
        XCTAssertEqual(captured?.anisette, original.anisette, "One Anisette snapshot serves the whole login.")
        XCTAssertEqual(captured?.email, original.email)
        XCTAssertEqual(captured?.serviceURL, original.serviceURL)
    }

    func testReauthenticationFallsBackWhenAppleChallengesAgain() async throws {
        let request = try GrandSlamExchangeFixture.request()

        let session = try await AppleIDSigningService().reauthenticatedSession(
            request: request,
            verifiedHeaders: verifiedHeaders
        ) { _ in
            try GrandSlamExchangeFixture.exchange(
                status: ["ec": -20101, "au": "trustedDeviceSecondaryAuth"],
                proof: .missing
            )
        }

        XCTAssertNil(session, "A second challenge must fall back instead of prompting for another code.")
    }

    func testReauthenticationFallsBackOnFailuresWithoutThrowing() async throws {
        let service = AppleIDSigningService()
        let request = try GrandSlamExchangeFixture.request()

        let rejected = try await service.reauthenticatedSession(
            request: request,
            verifiedHeaders: verifiedHeaders
        ) { _ in
            throw AppleIDAuthenticationError(httpStatusCode: 503, grandSlamCode: nil, reason: "unavailable")
        }
        let wrongProof = try await service.reauthenticatedSession(
            request: request,
            verifiedHeaders: verifiedHeaders
        ) { _ in
            try GrandSlamExchangeFixture.exchange(proof: .wrong)
        }

        XCTAssertNil(rejected)
        XCTAssertNil(wrongProof)
    }

    func testReauthenticationDoesNotSwallowCancellation() async {
        let task = Task<Void, any Error> {
            let request = try GrandSlamExchangeFixture.request()
            _ = try await AppleIDSigningService().reauthenticatedSession(
                request: request,
                verifiedHeaders: [:]
            ) { _ in
                while !Task.isCancelled { await Task.yield() }
                throw CancellationError()
            }
        }
        task.cancel()

        do {
            try await task.value
            XCTFail("Cancelling the sign-in must stop it instead of continuing with the fallback session.")
        } catch is CancellationError {
            // Expected.
        } catch {
            XCTFail("Expected CancellationError, got \(error).")
        }
    }
}

/// Builds synthetic SRP-complete exchanges whose proof and encrypted session payload are genuine.
private enum GrandSlamExchangeFixture {
    static let adsid = "1234567890"
    static let idmsToken = "fixture-idms-token"
    static let sessionKey = Data(repeating: 0x44, count: 32)
    static let sessionCookie = Data("fixture-session-cookie".utf8)

    private static let srpKey = Data(repeating: 0x33, count: 32)
    private static let clientPublicKey = Data(repeating: 0x0A, count: 256)
    private static let clientProof = Data(repeating: 0x0B, count: 32)

    private enum FixtureError: Error {
        case encryptionFailed
    }

    static func request(sessionHeaders: [String: String] = [:]) throws -> GrandSlamSRPRequest {
        let serviceURL = try XCTUnwrap(URL(string: "https://gsa.example.invalid/grandslam/GsService2"))
        return GrandSlamSRPRequest(
            email: "user@example.com",
            password: "fixture-password",
            serviceURL: serviceURL,
            anisette: AnisetteHeaderBundle(
                clientInfo: "fixture-client-info",
                userAgent: "fixture-user-agent",
                headers: ["X-Apple-I-MD": "fixture-otp", "X-Mme-Device-Id": "fixture-device"]
            ),
            sessionHeaders: sessionHeaders
        )
    }

    /// Which `M2` the synthetic server sends back.
    enum Proof {
        case valid
        case missing
        case wrong
    }

    static func exchange(
        status: [String: Any] = ["ec": 0],
        proof: Proof = .valid,
        sessionHeaders: [String: String] = [:]
    ) throws -> GrandSlamSRPExchange {
        let encryptedSession = try encryptedSessionPayload()
        var response: [String: Any] = ["Status": status, "spd": encryptedSession]
        switch proof {
        case .valid: response["M2"] = Data(SHA256.hash(data: clientPublicKey + clientProof + srpKey))
        case .wrong: response["M2"] = Data(repeating: 0x00, count: 32)
        case .missing: break
        }
        return GrandSlamSRPExchange(
            response: response,
            srpSessionKey: srpKey,
            clientPublicKey: clientPublicKey,
            clientProof: clientProof,
            sessionHeaders: sessionHeaders
        )
    }

    private static func encryptedSessionPayload() throws -> Data {
        let sessionData: [String: Any] = [
            "adsid": adsid,
            "GsIdmsToken": idmsToken,
            "sk": sessionKey,
            "c": sessionCookie
        ]
        let plist = try PropertyListSerialization.data(fromPropertyList: sessionData, format: .xml, options: 0)
        let material = GrandSlamAppTokenExchange.sessionPayloadDecryptionMaterial(srpKey: srpKey)
        return try aesCBCEncrypt(plist, key: material.key, iv: material.iv)
    }

    private static func aesCBCEncrypt(_ plaintext: Data, key: Data, iv: Data) throws -> Data {
        var outLength = 0
        var buffer = Data(count: plaintext.count + kCCBlockSizeAES128)
        let bufferCapacity = buffer.count
        let status: CCCryptorStatus = buffer.withUnsafeMutableBytes { outBuf in
            plaintext.withUnsafeBytes { inBuf in
                key.withUnsafeBytes { keyBuf in
                    iv.withUnsafeBytes { ivBuf in
                        CCCrypt(
                            CCOperation(kCCEncrypt),
                            CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionPKCS7Padding),
                            keyBuf.baseAddress,
                            key.count,
                            ivBuf.baseAddress,
                            inBuf.baseAddress,
                            plaintext.count,
                            outBuf.baseAddress,
                            bufferCapacity,
                            &outLength
                        )
                    }
                }
            }
        }
        guard status == kCCSuccess else { throw FixtureError.encryptionFailed }
        buffer.count = outLength
        return buffer
    }
}
