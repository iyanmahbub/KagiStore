//
//  ContainerIsolationTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

final class ContainerIsolationTests: XCTestCase {
    func testThisBuildDoesNotClaimGuestExecution() {
        XCTAssertFalse(ContainerIsolation.supportsGuestExecution)
    }

    func testTheLimitsCoverSandboxingExtensionsAndSigning() {
        let titles = ContainerIsolation.limitations.map(\.title).joined(separator: " ")
        XCTAssertTrue(titles.contains("Sandboxing"))
        XCTAssertTrue(titles.contains("App extensions"))
        XCTAssertTrue(titles.contains("Skipping codesigning"))
    }

    func testAContainerDescriptorIsNotInstallEvidence() {
        XCTAssertTrue(ContainerIsolation.stateNotice.contains("not evidence"))
        XCTAssertTrue(ContainerIsolation.stateNotice.contains("never enter the library lifecycle"))
    }

    func testUnknownJITStaysUnknown() {
        let disclosure = ContainerIsolation.jitDisclosure(deviceReportsJIT: nil)
        XCTAssertTrue(disclosure.contains("unknown"))
        XCTAssertFalse(disclosure.contains("available"))
    }

    func testAReportedVerdictIsQuotedWithoutClaimingControl() {
        XCTAssertTrue(
            ContainerIsolation.jitDisclosure(deviceReportsJIT: true).contains("cannot enable JIT"))
        XCTAssertTrue(
            ContainerIsolation.jitDisclosure(deviceReportsJIT: false).contains("must be signed"))
    }

    func testNothingInTheDisclosureCallsAContainerInstalled() {
        let text =
            ContainerIsolation.supportedMechanics.joined(separator: " ")
            + ContainerIsolation.limitations.map(\.detail).joined(separator: " ")
            + ContainerIsolation.stateNotice
        XCTAssertFalse(text.lowercased().contains("is installed"))
        XCTAssertFalse(text.lowercased().contains("parity"))
    }
}
