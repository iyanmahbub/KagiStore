//
//  FirstInstallationEvaluatorTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

final class FirstInstallationEvaluatorTests: XCTestCase {
    func testAFreeAccountWithNoComputerAndNoSignerIsBlocked() {
        let facts = DeviceFacts(iosMajorVersion: 17, account: .free)
        let outcome = FirstInstallationEvaluator.assess(facts)
        XCTAssertFalse(outcome.isInstallable)
        guard case let .blocked(summary, routes) = outcome else {
            return XCTFail("expected a refusal")
        }
        XCTAssertTrue(summary.contains("neither a signing app nor a computer"))
        XCTAssertFalse(routes.contains(where: \.isAvailable))
    }

    func testAnExistingSignerMakesTheHandoffRouteAvailable() {
        let facts = DeviceFacts(
            iosMajorVersion: 18, account: .free, hasExistingSignerApp: true)
        let outcome = FirstInstallationEvaluator.assess(facts)
        guard case let .installable(assessment) = outcome else {
            return XCTFail("expected the handoff route")
        }
        XCTAssertEqual(assessment.route, .onDeviceSignerHandoff)
    }

    func testAComputerWithAnyAccountMakesADevelopmentBuildAvailable() {
        for account in [DeviceFacts.AccountKind.free, .paid] {
            let facts = DeviceFacts(
                iosMajorVersion: 17, hasComputer: true, account: account)
            guard case let .installable(assessment) = FirstInstallationEvaluator.assess(facts) else {
                return XCTFail("expected a development build for \(account)")
            }
            XCTAssertEqual(assessment.route, .developmentBuild)
        }
    }

    func testMaintenanceRoutesAreNeverFirstInstallations() {
        let facts = DeviceFacts(
            iosMajorVersion: 17, account: .paid, hasSigningIdentity: true,
            hasMatchingProfile: true, hasPairingRecord: true, hasDeviceTransport: true)
        guard case let .installable(assessment) = FirstInstallationEvaluator.assess(facts) else {
            return XCTFail("a paid account with an identity and a transport can sign")
        }
        XCTAssertTrue(assessment.route.canPerformFirstInstallation)
        for route in InstallationRouteID.allCases where !route.canPerformFirstInstallation {
            let judged = FirstInstallationEvaluator.assess(route, facts)
            if judged.isAvailable {
                XCTFail("\(route.rawValue) cannot install KagiStore for the first time")
            }
        }
    }

    func testEveryMissingPrerequisiteIsNamed() {
        let facts = DeviceFacts(iosMajorVersion: 17, account: .free)
        let judged = FirstInstallationEvaluator.assess(.developmentBuild, facts)
        guard case let .missingPrerequisites(prerequisites) = judged.availability else {
            return XCTFail("expected prerequisites")
        }
        XCTAssertTrue(prerequisites.contains { $0.contains("Xcode") })
    }
}
