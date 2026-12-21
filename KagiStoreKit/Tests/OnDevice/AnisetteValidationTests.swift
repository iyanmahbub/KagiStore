//
//  AnisetteValidationTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// Shape checks for anisette payloads and user-entered server URLs —
/// the "anisette servers" behavior checklist item from the M7 parity
/// audit, asserted against KagiStore's own rules (custom URLs only,
/// LAN hosts may be plain HTTP, no credentials in the stored
/// endpoint).
final class AnisetteValidationTests: XCTestCase {
    // MARK: - Payload shape

    private let validFields = ["nonce": "n", "machine": "m", "serial": "s"]

    func testEmptyPayloadIsRejected() {
        XCTAssertThrowsError(
            try AnisetteValidator.validate(
                data: Data(),
                fields: validFields)
        ) { error in
            XCTAssertEqual(error as? AnisetteValidator.ValidationError, .empty)
        }
    }

    func testPayloadAboveTheSizeCapIsRejected() {
        let oversized = Data(count: AnisetteValidator.maximumSize + 1)
        XCTAssertThrowsError(
            try AnisetteValidator.validate(
                data: oversized,
                fields: validFields)
        ) { error in
            XCTAssertEqual(
                error as? AnisetteValidator.ValidationError,
                .tooLarge(AnisetteValidator.maximumSize + 1))
        }
    }

    func testPayloadExactlyAtTheSizeCapPasses() throws {
        let atCap = Data(count: AnisetteValidator.maximumSize)
        try AnisetteValidator.validate(data: atCap, fields: validFields)
    }

    func testEachRequiredFieldMustBePresentAndNonEmpty() {
        let payload = Data("x".utf8)
        for key in AnisetteValidator.requiredFields {
            var fields = validFields
            fields[key] = ""
            XCTAssertThrowsError(
                try AnisetteValidator.validate(data: payload, fields: fields)
            ) { error in
                XCTAssertEqual(
                    error as? AnisetteValidator.ValidationError,
                    .missingField(key))
            }
            fields.removeValue(forKey: key)
            XCTAssertThrowsError(
                try AnisetteValidator.validate(data: payload, fields: fields)
            ) { error in
                XCTAssertEqual(
                    error as? AnisetteValidator.ValidationError,
                    .missingField(key))
            }
        }
    }

    func testCompletePayloadPasses() throws {
        try AnisetteValidator.validate(
            data: Data("anisette".utf8),
            fields: validFields)
    }

    // MARK: - Server URL

    func testHTTPSIsAcceptedAnywhere() {
        XCTAssertNotNil(AnisetteServerURL.validatedServerURL("https://anisette.example.com"))
        XCTAssertNotNil(AnisetteServerURL.validatedServerURL("HTTPS://Anisette.Example.COM/path"))
    }

    func testPlainHTTPIsAcceptedForLocalNetworkHostsOnly() {
        for host in [
            "localhost", "box.local", "10.0.0.5", "192.168.1.10",
            "172.16.0.1", "172.31.255.255", "169.254.1.1",
        ] {
            XCTAssertNotNil(
                AnisetteServerURL.validatedServerURL("http://\(host)"),
                "http://\(host) is a LAN host")
        }
    }

    func testPlainHTTPIsRejectedForPublicHosts() {
        XCTAssertNil(AnisetteServerURL.validatedServerURL("http://anisette.example.com"))
        XCTAssertNil(
            AnisetteServerURL.validatedServerURL("http://172.32.0.1"),
            "second octet outside 16...31 is not the RFC 1918 block")
        XCTAssertNil(AnisetteServerURL.validatedServerURL("http://172.15.0.1"))
        XCTAssertNil(AnisetteServerURL.validatedServerURL("http://8.8.8.8"))
    }

    func testCredentialsQueryAndFragmentAreRejected() {
        XCTAssertNil(AnisetteServerURL.validatedServerURL("https://user:pass@anisette.example.com"))
        XCTAssertNil(AnisetteServerURL.validatedServerURL("https://anisette.example.com?token=abc"))
        XCTAssertNil(AnisetteServerURL.validatedServerURL("https://anisette.example.com#frag"))
    }

    func testUnusableStringsAreRejected() {
        XCTAssertNil(AnisetteServerURL.validatedServerURL(""))
        XCTAssertNil(AnisetteServerURL.validatedServerURL("not a url"))
        XCTAssertNil(AnisetteServerURL.validatedServerURL("ftp://anisette.example.com"))
        XCTAssertNil(AnisetteServerURL.validatedServerURL("https://"))
    }

    func testLANHostClassification() {
        XCTAssertTrue(AnisetteServerURL.isLANHost("LOCALHOST"))
        XCTAssertTrue(AnisetteServerURL.isLANHost("printer.local"))
        XCTAssertTrue(AnisetteServerURL.isLANHost("192.168.0.1"))
        XCTAssertTrue(AnisetteServerURL.isLANHost("172.20.1.1"))
        XCTAssertTrue(AnisetteServerURL.isLANHost("::1"))
        XCTAssertFalse(AnisetteServerURL.isLANHost("example.com"))
        XCTAssertFalse(AnisetteServerURL.isLANHost("172.32.1.1"))
        XCTAssertFalse(AnisetteServerURL.isLANHost("11.0.0.1"))
    }
}
