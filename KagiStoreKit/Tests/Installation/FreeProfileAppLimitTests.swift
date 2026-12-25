//
//  FreeProfileAppLimitTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// Free-profile account-limit classification and parsing.
///
/// installd's app-limit error and Apple's certificate-slot error are raw
/// strings; recognition must be case-insensitive, parsing must stay inside
/// installd's `{( ... )}` list, and an application identifier keeps its team
/// prefix unless that prefix is a plausible ten-character team identifier.
final class FreeProfileAppLimitTests: XCTestCase {
    private let sampleError = """
        error: install failed: error: Install failed
        Application verification failed: This device has reached the maximum number of installed apps using a free developer profile: {(
        "V4H6J97B85.com.illixion.apparition.V4H6J97B85",
        "U8T3Z4P7JT.com.illixion.apparition.U8T3Z4P7JT",
        "9T5F88VJFL.com.illixion.ppsspp.debug"
        )}
        """

    func testRecognizesAppLimitErrorCaseInsensitively() {
        XCTAssertTrue(FreeProfileAppLimit.isAppLimitError(sampleError))
        XCTAssertTrue(
            FreeProfileAppLimit.isAppLimitError(
                "MAXIMUM NUMBER OF INSTALLED APPS USING A FREE DEVELOPER PROFILE"))
        XCTAssertFalse(FreeProfileAppLimit.isAppLimitError("a routine install failure"))
        XCTAssertFalse(FreeProfileAppLimit.isAppLimitError(""))
    }

    func testParsesBlockingIdentifiersAndStripsTeamPrefixes() {
        let blocking = FreeProfileAppLimit.blockingBundleIdentifiers(in: sampleError)
        XCTAssertEqual(
            blocking,
            [
                "com.illixion.apparition.V4H6J97B85",
                "com.illixion.apparition.U8T3Z4P7JT",
                "com.illixion.ppsspp.debug",
            ])
    }

    func testNonAppLimitTextReturnsNil() {
        XCTAssertNil(
            FreeProfileAppLimit.blockingBundleIdentifiers(
                in: "Application verification failed for another reason"))
        XCTAssertNil(FreeProfileAppLimit.blockingBundleIdentifiers(in: ""))
    }

    func testAppLimitWithoutAListReturnsEmpty() {
        let message = "reached the maximum number of installed apps using a free developer profile"
        XCTAssertTrue(FreeProfileAppLimit.isAppLimitError(message))
        XCTAssertEqual(FreeProfileAppLimit.blockingBundleIdentifiers(in: message), [])
    }

    func testApplicationIdentifierPrefixRules() {
        XCTAssertEqual(
            FreeProfileAppLimit.bundleIdentifier(
                fromApplicationIdentifier: "V4H6J97B85.com.example.app"),
            "com.example.app")
        XCTAssertEqual(
            FreeProfileAppLimit.bundleIdentifier(
                fromApplicationIdentifier: "ABCDEFGHIJ.com.example.app"),
            "com.example.app")
        // Too short to be a team identifier: left intact.
        XCTAssertEqual(
            FreeProfileAppLimit.bundleIdentifier(
                fromApplicationIdentifier: "AB12.com.example.app"),
            "AB12.com.example.app")
        // Lowercase letters are not team identifiers: left intact.
        XCTAssertEqual(
            FreeProfileAppLimit.bundleIdentifier(
                fromApplicationIdentifier: "ab12345678.com.example.app"),
            "ab12345678.com.example.app")
        // No prefix at all.
        XCTAssertEqual(
            FreeProfileAppLimit.bundleIdentifier(
                fromApplicationIdentifier: "com.example.app"),
            "com.example.app")
    }

    func testRecognizesCertificateSlotError() {
        XCTAssertTrue(
            FreeProfileAppLimit.isCertificateSlotError(
                "Error 7460: could not create a certificate"))
        XCTAssertTrue(
            FreeProfileAppLimit.isCertificateSlotError(
                "maximum number of certificates reached"))
        XCTAssertFalse(
            FreeProfileAppLimit.isCertificateSlotError("a certificate was revoked"))
    }
}
