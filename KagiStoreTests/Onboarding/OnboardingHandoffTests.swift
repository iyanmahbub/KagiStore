//
//  OnboardingHandoffTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStore

final class OnboardingHandoffTests: XCTestCase {
    func testDiscoveredFilesDoNotSkipValidationOrMarkTheAppReady() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("onboarding-handoff-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        try Data("not a pairing record".utf8)
            .write(to: directory.appendingPathComponent("device.mobiledevicepairing"))
        try Data("not a certificate".utf8)
            .write(to: directory.appendingPathComponent("signing.p12"))

        let handoff = OnboardingHandoff.scan(directory: directory)
        let plan = OnboardingPathPlan(iOSVersionMajor: 27, minor: 0)

        XCTAssertTrue(handoff.foundPairingRecordFile)
        XCTAssertTrue(handoff.foundCertificateFile)
        XCTAssertTrue(handoff.foundBothFiles)
        XCTAssertEqual(handoff.suggestedStep(for: plan), .welcome)
        XCTAssertTrue(handoff.banner?.contains("not been validated") == true)
        XCTAssertTrue(handoff.banner?.contains("connected yet") == true)
    }

    func testSinglePairingFileIsNotReportedAsAnAuthenticatedSession() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("onboarding-pairing-only-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        try Data("unvalidated".utf8)
            .write(to: directory.appendingPathComponent("device.mobiledevicepairing"))

        let handoff = OnboardingHandoff.scan(directory: directory)

        XCTAssertTrue(handoff.foundPairingRecordFile)
        XCTAssertFalse(handoff.foundCertificateFile)
        XCTAssertTrue(handoff.banner?.contains("authenticate a live session") == true)
    }

    func testUnreadableDirectoryProducesNoHandoff() {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("missing-handoff-\(UUID().uuidString)", isDirectory: true)
        let handoff = OnboardingHandoff.scan(directory: missing)
        XCTAssertNil(handoff.banner)
        XCTAssertEqual(
            handoff.suggestedStep(
                for: OnboardingPathPlan(iOSVersionMajor: 27, minor: 0)), .welcome)
    }
}
