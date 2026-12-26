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
        let facts = DeviceFacts(
            iosMajorVersion: 17, hasComputer: false, account: .free,
            hasExistingSignerApp: false)
        let outcome = FirstInstallationEvaluator.assess(facts)
        XCTAssertFalse(outcome.isInstallable)
        guard case let .blocked(summary, routes) = outcome else {
            return XCTFail("expected a refusal once both facts are known")
        }
        XCTAssertTrue(summary.contains("neither a signing app nor a computer"))
        XCTAssertFalse(routes.contains(where: \.isAvailable))
        XCTAssertTrue(routes.contains { route in
            if case .missingPrerequisites = route.availability { return true }
            return false
        })
    }

    func testUnknownFactsAskRatherThanRefuse() {
        let facts = DeviceFacts(iosMajorVersion: 17, account: .free)
        let outcome = FirstInstallationEvaluator.assess(facts)
        guard case let .needsAnswers(summary, routes) = outcome else {
            return XCTFail("unknown facts must not be reported as a refusal")
        }
        XCTAssertTrue(summary.contains("Two facts decide this"))
        let handoff = routes.first { $0.route == .onDeviceSignerHandoff }
        guard case let .undetermined(labels)? = handoff?.availability else {
            return XCTFail("the handoff route needs an answer, not a guess")
        }
        XCTAssertEqual(labels, ["a signing app already on this device"])
    }

    func testAnExistingSignerMakesTheHandoffRouteAvailable() {
        let facts = DeviceFacts(
            iosMajorVersion: 18, account: .free, hasExistingSignerApp: true)
        guard case let .installable(assessment) = FirstInstallationEvaluator.assess(facts) else {
            return XCTFail("expected the handoff route")
        }
        XCTAssertEqual(assessment.route, .onDeviceSignerHandoff)
        XCTAssertTrue(assessment.nextStep.contains("signing app"))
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

    func testAComputerWithoutAnAccountIsNotYetEnough() {
        let facts = DeviceFacts(iosMajorVersion: 17, hasComputer: true)
        guard case let .needsAnswers(_, routes) = FirstInstallationEvaluator.assess(facts) else {
            return XCTFail("a missing account is unknown, not satisfied")
        }
        let build = routes.first { $0.route == .developmentBuild }
        guard case let .undetermined(labels)? = build?.availability else {
            return XCTFail("expected the account to be undetermined")
        }
        XCTAssertEqual(labels, ["an Apple ID to sign with"])
    }

    func testMaintenanceRoutesAreNeverFirstInstallations() {
        let facts = DeviceFacts(
            iosMajorVersion: 17, hasComputer: true, account: .paid,
            hasSigningIdentity: true, hasMatchingProfile: true, hasPairingRecord: true,
            hasDeviceTransport: true)
        for route in InstallationRouteID.allCases where !route.canPerformFirstInstallation {
            let judged = FirstInstallationEvaluator.assess(route, facts)
            XCTAssertFalse(judged.isAvailable, "\(route.rawValue) cannot first-install KagiStore")
            guard case .notApplicable = judged.availability else {
                return XCTFail("\(route.rawValue) should be out of scope for a first install")
            }
        }
    }

    func testEveryPrerequisiteIsNamedEvenWhenTheRouteIsAvailable() {
        let facts = DeviceFacts(iosMajorVersion: 17, hasComputer: true, account: .free)
        let judged = FirstInstallationEvaluator.assess(.developmentBuild, facts)
        XCTAssertEqual(judged.prerequisites.count, 2)
        XCTAssertTrue(judged.prerequisites.contains { $0.contains("Xcode") })
    }

    func testChangingOneFactChangesTheVerdict() {
        var facts = DeviceFacts(
            iosMajorVersion: 17, hasComputer: false, account: .free,
            hasExistingSignerApp: false)
        guard case .blocked = FirstInstallationEvaluator.assess(facts) else {
            return XCTFail("expected a refusal")
        }
        facts.hasExistingSignerApp = true
        guard case let .installable(assessment) = FirstInstallationEvaluator.assess(facts) else {
            return XCTFail("one changed fact must change the verdict")
        }
        XCTAssertEqual(assessment.route, .onDeviceSignerHandoff)
    }
}
