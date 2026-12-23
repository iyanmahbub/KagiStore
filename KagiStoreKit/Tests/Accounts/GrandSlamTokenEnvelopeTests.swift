//
//  GrandSlamTokenEnvelopeTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import CryptoKit
import Foundation
import XCTest
@testable import KagiStoreKit

final class GrandSlamTokenEnvelopeTests: XCTestCase {
    private let key = Data(repeating: 0x42, count: 32)
    private let appleHeader = Data("XYZ".utf8)

    private func seal(
        _ plaintext: Data,
        key: Data,
        header: Data,
        nonceLength: Int = 16
    ) throws -> Data {
        let nonceBytes = Data(repeating: 0x25, count: nonceLength)
        let nonce = try AES.GCM.Nonce(data: nonceBytes)
        let sealed = try AES.GCM.seal(
            plaintext,
            using: SymmetricKey(data: key),
            nonce: nonce,
            authenticating: header
        )
        return header + nonceBytes + sealed.ciphertext + sealed.tag
    }

    private func failure(opening blob: Data, with key: Data) -> GrandSlamTokenDecryptionError? {
        do {
            _ = try GrandSlamTokenEnvelope(blob: blob).open(using: key)
            return nil
        } catch {
            return error as? GrandSlamTokenDecryptionError
        }
    }

    // MARK: - Envelope

    func testOpensAnEnvelopeWithTheHeaderAppleSends() throws {
        let plaintext = Data("apple-envelope".utf8)
        let blob = try seal(plaintext, key: key, header: appleHeader)

        XCTAssertEqual(try GrandSlamTokenEnvelope(blob: blob).open(using: key), plaintext)
    }

    func testTheHeaderIsAuthenticatedButNeverInterpreted() throws {
        let plaintext = Data("any-header".utf8)
        let headers = [
            appleHeader,
            Data([0x00, 0x00, 0x01]),
            Data([0x00, 0x00, 0x02]),
            Data([0xFF, 0x10, 0x7F]),
        ]

        for header in headers {
            let blob = try seal(plaintext, key: key, header: header)
            XCTAssertEqual(try GrandSlamTokenEnvelope(blob: blob).open(using: key), plaintext)
        }
    }

    func testOpensATwelveByteNonceEnvelope() throws {
        let plaintext = Data("short-nonce".utf8)
        let blob = try seal(plaintext, key: key, header: appleHeader, nonceLength: 12)

        XCTAssertEqual(try GrandSlamTokenEnvelope(blob: blob).open(using: key), plaintext)
    }

    func testChangingTheHeaderAfterSealingBreaksAuthentication() throws {
        var blob = try seal(Data("secret".utf8), key: key, header: appleHeader)
        blob[0] = 0x00
        let tampered = blob

        XCTAssertEqual(
            failure(opening: tampered, with: key),
            GrandSlamTokenDecryptionError.authenticationFailed(header: "00 59 5a", byteCount: tampered.count)
        )
    }

    func testReportsTheKeyLengthBeforeLookingAtTheBlob() throws {
        let blob = try seal(Data("secret".utf8), key: key, header: appleHeader)

        for length in [0, 16, 31, 33] {
            XCTAssertEqual(
                failure(opening: blob, with: Data(repeating: 0x42, count: length)),
                GrandSlamTokenDecryptionError.invalidKeyLength(length)
            )
        }
    }

    func testReportsATruncatedBlobWithItsSize() {
        for length in [0, 3, 35] {
            XCTAssertEqual(
                failure(opening: Data(repeating: 0x01, count: length), with: key),
                GrandSlamTokenDecryptionError.truncated(byteCount: length)
            )
        }
    }

    func testReportsAnAuthenticationFailureWithTheHeaderAndSize() throws {
        let blob = try seal(Data("secret".utf8), key: key, header: appleHeader)
        let otherSessionKey = Data(repeating: 0x24, count: 32)

        XCTAssertEqual(
            failure(opening: blob, with: otherSessionKey),
            GrandSlamTokenDecryptionError.authenticationFailed(header: "58 59 5a", byteCount: blob.count)
        )
    }

    func testFailureTextsArePlainAndSeparateParameterProblemsFromSessionMismatch() {
        let authentication = GrandSlamTokenDecryptionError.authenticationFailed(header: "58 59 5a", byteCount: 52)

        XCTAssertFalse(authentication.isParameterFailure)
        XCTAssertTrue(GrandSlamTokenDecryptionError.invalidKeyLength(31).isParameterFailure)
        XCTAssertTrue(GrandSlamTokenDecryptionError.truncated(byteCount: 3).isParameterFailure)
        XCTAssertEqual(
            authentication.reason,
            "the encrypted token failed authentication (envelope header 58 59 5a, 52 bytes)"
        )
        XCTAssertFalse(authentication.localizedDescription.contains("CryptoKit"))
        XCTAssertTrue(authentication.localizedDescription.contains("failed authentication"))
    }

    func testHeaderDescriptionToleratesBlobsShorterThanTheHeader() {
        XCTAssertEqual(GrandSlamTokenEnvelope(blob: Data([0x58])).headerDescription, "58")
        XCTAssertEqual(GrandSlamTokenEnvelope(blob: Data()).headerDescription, "")
    }

    // MARK: - Response summary

    func testSummaryKeepsApplesCodeMessageAndOnlyFieldNames() {
        let secret = "very-secret-idms-token-value-1234567890"
        let payload: [String: Any] = [
            "Status": ["ec": -22406, "em": "Your account is locked"],
            "et": Data([1, 2, 3]),
            "GsIdmsToken": secret,
        ]

        let summary = GrandSlamResponseSummary(payload: payload, rootFields: ["Response"])

        XCTAssertEqual(summary.code, "-22406")
        XCTAssertEqual(summary.message, "Your account is locked")
        XCTAssertEqual(summary.fields, ["Response"])
        XCTAssertEqual(summary.nestedFields, ["GsIdmsToken", "Status", "et"])
        XCTAssertTrue(summary.traceDescription.contains("Apple ec -22406, em Your account is locked"))
        XCTAssertTrue(summary.traceDescription.contains("Response fields: GsIdmsToken, Status, et"))
        XCTAssertFalse(summary.traceDescription.contains(secret))
    }

    func testSummaryReadsAWrappedReplyWhenTheRootIsNotKnown() {
        let payload: [String: Any] = [
            "Response": ["Status": ["ec": 0], "et": Data([9])],
            "Header": ["Version": "1.0.1"],
        ]

        let summary = GrandSlamResponseSummary(payload: payload)

        XCTAssertEqual(summary.code, "0")
        XCTAssertNil(summary.message)
        XCTAssertEqual(summary.fields, ["Header", "Response"])
        XCTAssertEqual(summary.nestedFields, ["Status", "et"])
    }

    func testSummaryWithoutNestedResponseListsOnlyRootFields() {
        let summary = GrandSlamResponseSummary(payload: ["Status": ["ec": 0], "et": Data([9])])

        XCTAssertEqual(summary.fields, ["Status", "et"])
        XCTAssertTrue(summary.nestedFields.isEmpty)
        XCTAssertFalse(summary.traceDescription.contains("Response fields"))
    }

    func testSummaryRedactsTokenLikeWordsInApplesMessage() {
        let leaked = "abcdefghijklmnopqrstuvwxyz0123456789"
        let payload: [String: Any] = ["Status": ["ec": -22406, "em": "token \(leaked) expired"]]

        let summary = GrandSlamResponseSummary(payload: payload)

        XCTAssertEqual(summary.message, "token [redacted] expired")
        XCTAssertFalse(summary.traceDescription.contains(leaked))
    }

    func testSummaryCapsAndSortsTheFieldNames() {
        var payload: [String: Any] = [:]
        for index in 100..<140 {
            payload["field\(index)"] = index
        }

        let names = GrandSlamResponseSummary.fieldNames(in: payload)

        XCTAssertEqual(names.count, GrandSlamResponseSummary.fieldLimit)
        XCTAssertEqual(names.first, "field100")
        XCTAssertEqual(names, names.sorted())
    }

    func testSummaryNamesTheKindOfAValueWithoutShowingIt() {
        XCTAssertEqual(GrandSlamResponseSummary.kind(of: nil), "absent")
        XCTAssertEqual(GrandSlamResponseSummary.kind(of: Data([1])), "data")
        XCTAssertEqual(GrandSlamResponseSummary.kind(of: "text"), "text")
        XCTAssertEqual(GrandSlamResponseSummary.kind(of: 7), "a number")
        XCTAssertEqual(GrandSlamResponseSummary.kind(of: [1, 2]), "a list")
        XCTAssertEqual(GrandSlamResponseSummary.kind(of: ["a": 1]), "a dictionary")
    }

    func testAppleStatusLeadsWithApplesMessageOnlyForARealFailure() {
        let locked = GrandSlamResponseSummary(payload: ["Status": ["ec": -22406, "em": "Account locked"]])
        let silent = GrandSlamResponseSummary(payload: ["Status": ["ec": -22406]])
        let success = GrandSlamResponseSummary(payload: ["Status": ["ec": 0, "em": "Success"]])
        let bare = GrandSlamResponseSummary(payload: [:])

        XCTAssertEqual(locked.appleStatus(reason: "ignored"), "Apple code -22406: Account locked")
        XCTAssertEqual(silent.appleStatus(reason: "the reason"), "Apple code -22406: the reason")
        XCTAssertEqual(success.appleStatus(reason: "the reason"), "Apple code 0: Success; the reason")
        XCTAssertEqual(bare.appleStatus(reason: "the reason"), "Apple code none: the reason")
    }
}
