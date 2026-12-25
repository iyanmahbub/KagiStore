//
//  InstallExplainerTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// Install-error guidance: recognizable failure text maps onto a
/// concrete next step, unknown failures stay silent, and matching is
/// case-insensitive.
///
/// Re-expresses the install-error-explainer scenarios — known errors get
/// guidance, unknown errors return nothing, the raw detail is what the
/// message carries — against KagiStore's `InstallFailureExplainer`.
final class InstallExplainerTests: XCTestCase {
    func testKnownFailurePhrasesGetGuidance() {
        let pairs: [(message: String, expected: String)] = [
            (
                "The profile's application-identifier does not match this package",
                "Choose a profile that covers the app's bundle identifier"
            ),
            (
                "codesign failed: sealed resource is modified",
                "Re-download the package"
            ),
            (
                "The device is out of storage. Free some space and retry.",
                "Free some space and retry"
            ),
            (
                "The signing profile was revoked on the portal.",
                "Import a renewed profile"
            ),
            (
                "timed out connecting to the download host",
                "Check the connection and retry"
            ),
            ("The install was cancelled.", "The install was cancelled."),
        ]
        for pair in pairs {
            let guidance = InstallFailureExplainer.guidance(for: pair.message)
            XCTAssertNotNil(guidance, "no guidance for: \(pair.message)")
            XCTAssertTrue(
                guidance?.contains(pair.expected) == true,
                "guidance for \(pair.message) should mention \(pair.expected)")
        }
    }

    func testUnknownFailureTextReturnsNil() {
        XCTAssertNil(
            InstallFailureExplainer.guidance(
                for: "Something nobody has seen before"))
        XCTAssertNil(InstallFailureExplainer.guidance(for: ""))
    }

    func testMatchingIsCaseInsensitive() {
        let upper = InstallFailureExplainer.guidance(
            for: "APPLICATION-IDENTIFIER MISMATCH")
        XCTAssertNotNil(upper)
        let mixed = InstallFailureExplainer.guidance(
            for: "Device Is Out Of Storage")
        XCTAssertNotNil(mixed)
    }

    func testFirstMatchingRuleWinsDeterministically() {
        // "application-identifier" appears before the generic signature
        // rule in the table; a message carrying both must resolve to the
        // bundle-identifier guidance, every time.
        let message = "application-identifier mismatch while checking the signature"
        let guidance = InstallFailureExplainer.guidance(for: message)
        XCTAssertEqual(
            guidance,
            InstallFailureExplainer.guidance(
                for: "The application-identifier does not match"))
    }

    func testCancelledInstallHasItsOwnGuidance() {
        XCTAssertEqual(
            InstallFailureExplainer.guidance(for: "cancelled"),
            "The install was cancelled.")
    }

    func testAppLimitErrorNamesBlockingApps() {
        let message = """
            Application verification failed: This device has reached the maximum number of installed apps using a free developer profile: {(
            "V4H6J97B85.com.illixion.apparition.V4H6J97B85",
            "9T5F88VJFL.com.illixion.ppsspp.debug"
            )}
            """
        let guidance = InstallFailureExplainer.guidance(for: message)
        XCTAssertNotNil(guidance)
        XCTAssertTrue(guidance?.contains("maximum number of apps") == true)
        XCTAssertTrue(
            guidance?.contains("com.illixion.apparition.V4H6J97B85") == true)
        XCTAssertTrue(guidance?.contains("com.illixion.ppsspp.debug") == true)
    }

    func testAppLimitErrorWithoutListStillGuides() {
        let guidance = InstallFailureExplainer.guidance(
            for: "reached the maximum number of installed apps using a free developer profile")
        XCTAssertNotNil(guidance)
        XCTAssertTrue(guidance?.contains("Remove one of them") == true)
    }

    func testCertificateSlotErrorHasItsOwnGuidance() {
        let guidance = InstallFailureExplainer.guidance(
            for: "Error 7460: maximum number of certificates")
        XCTAssertNotNil(guidance)
        XCTAssertTrue(guidance?.contains("certificate slot") == true)
    }
}
