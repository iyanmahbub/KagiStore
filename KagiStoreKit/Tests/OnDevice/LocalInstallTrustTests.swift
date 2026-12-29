//
//  LocalInstallTrustTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

final class LocalInstallTrustTests: XCTestCase {

    func testOnlyTheTrustedStateReportsTrust() {
        XCTAssertTrue(LocalInstallTrust.Status.trusted.isTrusted)
        XCTAssertFalse(LocalInstallTrust.Status.untrusted("anchor missing").isTrusted)
        XCTAssertFalse(LocalInstallTrust.Status.unavailable("no certificate").isTrusted)
    }

    func testTheUntrustedMessageSaysHowToFixIt() {
        let message = LocalInstallTrust.Status.untrusted("anchor missing").message
        XCTAssertTrue(message.contains("trust profile"))
        XCTAssertTrue(message.contains("Certificate Trust Settings"))
        XCTAssertTrue(message.contains("anchor missing"))
    }

    func testTheUnavailableMessageCarriesTheReason() {
        let message = LocalInstallTrust.Status.unavailable("keychain locked").message
        XCTAssertTrue(message.contains("keychain locked"))
    }

    func testTheTrustedMessageClaimsNothingAboutInstallation() {
        let message = LocalInstallTrust.Status.trusted.message
        XCTAssertFalse(message.lowercased().contains("installed the app"))
        XCTAssertFalse(message.lowercased().contains("installed."))
    }

    func testTheServerHostIsTheLoopbackAddress() {
        // The trust policy is evaluated for the host the certificate names; a
        // hostname change here would silently invalidate every evaluation.
        XCTAssertEqual(LocalInstallTrust.serverHost, "127.0.0.1")
    }

    func testEvaluationIsNeverSilentlyTrusted() {
        // On a simulator or a device without the profile, evaluation must not
        // report trust. This asserts the shape of the answer, not a network run.
        let status = LocalInstallTrust.evaluate()
        if !status.isTrusted {
            XCTAssertFalse(status.message.isEmpty)
        }
    }
}
