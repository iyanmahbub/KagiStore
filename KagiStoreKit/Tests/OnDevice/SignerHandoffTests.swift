//
//  SignerHandoffTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

final class SignerHandoffTests: XCTestCase {
    private func record() -> SignerHandoffRecord {
        SignerHandoffRecord(
            bundleIdentifier: "com.example.app",
            displayName: "Example",
            version: "1.2.3",
            build: "45",
            originalSHA256: String(repeating: "a", count: 64))
    }

    func testTheHappyPathNeedsEveryStage() throws {
        var subject = record()
        try subject.advance(to: .inspected)
        try subject.advance(to: .awaitingSigner)
        try subject.advance(to: .sentToSigner)
        try subject.advance(to: .signedReturned)
        try subject.advance(to: .readyForHandoff)
        try subject.advance(to: .handoffCompleted)
        try subject.advance(to: .outcomeUnknown)
        XCTAssertEqual(subject.stage, .outcomeUnknown)
        XCTAssertNotNil(subject.sentAt)
        XCTAssertNotNil(subject.returnedAt)
    }

    func testNoStageClaimsInstallation() {
        for stage in SignerHandoffStage.allCases {
            XCTAssertFalse(stage.isInstallationEvidence, "\(stage.rawValue) must not claim installed")
        }
    }

    func testAReturnedPackageCannotSkipRevalidation() {
        var subject = record()
        XCTAssertThrowsError(try subject.advance(to: .readyForHandoff))
        XCTAssertEqual(subject.stage, .imported)
    }

    func testOnlyDocumentedHandoffMethodsExist() {
        XCTAssertEqual(
            Set(SignerHandoffMethod.allCases),
            [.shareSheet, .saveToFiles, .documentPickerReturn])
        XCTAssertTrue(SignerHandoffMethod.shareSheet.sendsPackage)
        XCTAssertFalse(SignerHandoffMethod.documentPickerReturn.sendsPackage)
    }

    func testExpiryGuidanceUsesThePackagesOwnDate() {
        let expiry = Date(timeIntervalSince1970: 1_800_000_000)
        var subject = record()
        subject.profileExpiry = expiry
        let before = subject.expiryGuidance(at: expiry.addingTimeInterval(-3 * 86_400))
        XCTAssertEqual(before?.contains("expires in 3 day"), true)
        let after = subject.expiryGuidance(at: expiry.addingTimeInterval(2 * 86_400))
        XCTAssertEqual(after?.contains("expired 2 day"), true)
    }

    func testAMissingProfileIsReportedRatherThanGuessed() {
        let subject = record()
        XCTAssertTrue(subject.expiryGuidance()?.contains("No provisioning profile") == true)
    }

    func testFailureCanRetryThroughAwaitingSigner() throws {
        var subject = record()
        try subject.advance(to: .inspected)
        try subject.advance(to: .awaitingSigner)
        try subject.advance(to: .failed)
        try subject.advance(to: .awaitingSigner)
        XCTAssertNil(subject.failureReason)
    }

    func testMismatchMessagesNameBothSides() {
        let error = SignerHandoffError.bundleMismatch(expected: "a.b", found: "c.d")
        XCTAssertEqual(error.errorDescription, "The returned package is for c.d, not a.b.")
    }
}
