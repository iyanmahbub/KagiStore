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
            hasExistingSignerApp: false, hasInstallablePackage: false)
        let outcome = FirstInstallationEvaluator.assess(facts)
        XCTAssertFalse(outcome.isInstallable)
        guard case let .blocked(summary, routes) = outcome else {
            return XCTFail("expected a refusal once both facts are known")
        }
        XCTAssertTrue(summary.contains("neither a signing app nor a computer"))
        XCTAssertFalse(routes.contains(where: \.isAvailable))
        XCTAssertTrue(
            routes.contains { route in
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
            return XCTFail("the handoff route needs answers, not guesses")
        }
        XCTAssertEqual(
            labels,
            [
                "a signing app already on this device with your Apple ID configured",
                "a trusted KagiStore IPA file ready to open in that app",
            ])
    }

    func testAnExistingSignerMakesTheHandoffRouteAvailable() {
        let facts = DeviceFacts(
            iosMajorVersion: 18, account: .free, hasExistingSignerApp: true,
            hasInstallablePackage: true)
        guard case let .installable(assessment) = FirstInstallationEvaluator.assess(facts) else {
            return XCTFail("expected the handoff route")
        }
        XCTAssertEqual(assessment.route, .onDeviceSignerHandoff)
        XCTAssertTrue(assessment.nextStep.contains("signing app"))
    }

    func testAComputerWithAnyAccountMakesADevelopmentBuildAvailable() {
        for account in [DeviceFacts.AccountKind.free, .paid] {
            let facts = DeviceFacts(
                iosMajorVersion: 17, hasComputer: true, hasMacWithXcode: true,
                hasAppleID: true, hasDeveloperMode: true, account: account)
            guard case let .installable(assessment) = FirstInstallationEvaluator.assess(facts) else {
                return XCTFail("expected a development build for \(account)")
            }
            XCTAssertEqual(assessment.route, .developmentBuild)
        }
    }

    func testTestFlightRequiresAProcessedBuildInAdditionToPaidMembershipAndMac() {
        let withoutBuild = DeviceFacts(
            iosMajorVersion: 17, hasComputer: true, hasMacWithXcode: true,
            account: .paid, hasTestFlightBuildReady: false)
        guard case let .missingPrerequisites(missing) = FirstInstallationEvaluator.assess(.testFlight, withoutBuild).availability else {
            return XCTFail("TestFlight must not be available before a build is processed")
        }
        XCTAssertEqual(missing, ["a processed App Store Connect build available in TestFlight"])

        var ready = withoutBuild
        ready.hasTestFlightBuildReady = true
        XCTAssertTrue(FirstInstallationEvaluator.assess(.testFlight, ready).isAvailable)
    }

    func testUnknownTestFlightBuildStateRemainsUndetermined() {
        let facts = DeviceFacts(
            iosMajorVersion: 17, hasComputer: true, hasMacWithXcode: true,
            account: .paid)
        guard case let .undetermined(labels) = FirstInstallationEvaluator.assess(.testFlight, facts).availability else {
            return XCTFail("unknown TestFlight build state must not be assumed ready")
        }
        XCTAssertEqual(labels, ["a processed App Store Connect build available in TestFlight"])
    }

    func testXcodeNeedsAnAppleIDButDoesNotNeedPaidMembership() {
        let facts = DeviceFacts(
            iosMajorVersion: 17, hasComputer: true, hasMacWithXcode: true,
            hasAppleID: true, hasDeveloperMode: true, account: .free)
        let assessment = FirstInstallationEvaluator.assess(.developmentBuild, facts)
        XCTAssertTrue(assessment.isAvailable)
        XCTAssertFalse(
            assessment.prerequisites.contains {
                $0.localizedCaseInsensitiveContains("paid")
            })
    }

    func testXcodeRouteNeedsDeveloperModeButAdHocDoesNot() {
        let xcodeFacts = DeviceFacts(
            iosMajorVersion: 17, hasComputer: true, hasMacWithXcode: true,
            hasAppleID: true, hasDeveloperMode: false, account: .free)
        guard case .missingPrerequisites = FirstInstallationEvaluator.assess(.developmentBuild, xcodeFacts).availability else {
            return XCTFail("Xcode development build requires Developer Mode")
        }

        let adHocFacts = DeviceFacts(
            iosMajorVersion: 17, hasComputer: true, hasMacWithXcode: true,
            hasAppleID: true, hasDeveloperMode: false, account: .paid,
            hasMatchingProfile: true, hasMatchingAdHocIdentity: true, hasAdHocDeliveryReady: true)
        XCTAssertTrue(FirstInstallationEvaluator.assess(.adHocOTA, adHocFacts).isAvailable)
    }

    func testAComputerWithoutAnAccountIsNotYetEnough() {
        let facts = DeviceFacts(
            iosMajorVersion: 17, hasComputer: true, hasMacWithXcode: true,
            hasDeveloperMode: true)
        guard case let .needsAnswers(_, routes) = FirstInstallationEvaluator.assess(facts) else {
            return XCTFail("a missing account is unknown, not satisfied")
        }
        let build = routes.first { $0.route == .developmentBuild }
        guard case let .undetermined(labels)? = build?.availability else {
            return XCTFail("expected the account to be undetermined")
        }
        XCTAssertEqual(labels, ["an Apple ID to sign with"])
    }

    func testAdHocOTARequiresComputerPaidMembershipAndDeviceProfileButNotPairingTransport() {
        let eligible = DeviceFacts(
            iosMajorVersion: 17, hasComputer: true, hasMacWithXcode: false, account: .paid,
            hasMatchingProfile: true, hasMatchingAdHocIdentity: true, hasAdHocDeliveryReady: true, hasDeviceTransport: false)
        let assessment = FirstInstallationEvaluator.assess(.adHocOTA, eligible)
        XCTAssertTrue(assessment.isAvailable)
        XCTAssertEqual(assessment.prerequisites.count, 5)
        XCTAssertFalse(assessment.prerequisites.contains { $0.localizedCaseInsensitiveContains("transport") })
        XCTAssertTrue(assessment.prerequisites.contains { $0.localizedCaseInsensitiveContains("distribution identity") })
        XCTAssertTrue(assessment.prerequisites.contains { $0.localizedCaseInsensitiveContains("HTTPS") })

        let freeAccount = DeviceFacts(
            iosMajorVersion: 17, hasComputer: true, account: .free,
            hasMatchingProfile: true, hasMatchingAdHocIdentity: true, hasAdHocDeliveryReady: true)
        guard case .missingPrerequisites = FirstInstallationEvaluator.assess(.adHocOTA, freeAccount).availability else {
            return XCTFail("Ad Hoc distribution requires paid membership")
        }

        let noComputer = DeviceFacts(
            iosMajorVersion: 17, hasComputer: false, account: .paid,
            hasMatchingProfile: true, hasMatchingAdHocIdentity: true, hasAdHocDeliveryReady: true)
        guard case .missingPrerequisites = FirstInstallationEvaluator.assess(.adHocOTA, noComputer).availability else {
            return XCTFail("Ad Hoc packaging and registration require a computer")
        }
    }

    func testWindowsOrLinuxComputerCanUseAdHocButNotXcodeOrTestFlight() {
        let facts = DeviceFacts(
            iosMajorVersion: 17, hasComputer: true, hasMacWithXcode: false,
            account: .paid, hasMatchingProfile: true, hasMatchingAdHocIdentity: true, hasAdHocDeliveryReady: true)
        let outcome = FirstInstallationEvaluator.assess(facts)
        guard case let .installable(assessment) = outcome else {
            return XCTFail("expected the Ad Hoc route on a non-Mac computer")
        }
        XCTAssertEqual(assessment.route, .adHocOTA)
        guard case .missingPrerequisites = FirstInstallationEvaluator.assess(.developmentBuild, facts).availability else {
            return XCTFail("Xcode development build requires a Mac with Xcode")
        }
        guard case .missingPrerequisites = FirstInstallationEvaluator.assess(.testFlight, facts).availability else {
            return XCTFail("TestFlight upload requires a Mac with Xcode")
        }
    }

    func testAdHocOTARejectsMissingMatchingIdentityAndHTTPSDelivery() {
        let missingIdentity = DeviceFacts(
            iosMajorVersion: 17, hasComputer: true, account: .paid,
            hasMatchingProfile: true, hasMatchingAdHocIdentity: false,
            hasAdHocDeliveryReady: true)
        guard
            case let .missingPrerequisites(labels) =
                FirstInstallationEvaluator.assess(.adHocOTA, missingIdentity).availability
        else { return XCTFail("a profile without its matching usable distribution identity must be refused") }
        XCTAssertTrue(labels.contains { $0.localizedCaseInsensitiveContains("distribution identity") })

        let missingDelivery = DeviceFacts(
            iosMajorVersion: 17, hasComputer: true, account: .paid,
            hasMatchingProfile: true, hasMatchingAdHocIdentity: true,
            hasAdHocDeliveryReady: false)
        guard
            case let .missingPrerequisites(deliveryLabels) =
                FirstInstallationEvaluator.assess(.adHocOTA, missingDelivery).availability
        else { return XCTFail("Ad Hoc OTA must not be offered without HTTPS package and manifest delivery") }
        XCTAssertTrue(deliveryLabels.contains { $0.localizedCaseInsensitiveContains("HTTPS") })
    }

    func testAdHocOTAUnknownIdentityAndDeliveryRemainUndetermined() {
        let facts = DeviceFacts(
            iosMajorVersion: 17, hasComputer: true, account: .paid,
            hasMatchingProfile: true)
        guard
            case let .undetermined(labels) =
                FirstInstallationEvaluator.assess(.adHocOTA, facts).availability
        else { return XCTFail("unverified identity and delivery readiness must remain unknown") }
        XCTAssertEqual(labels.count, 2)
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
        XCTAssertEqual(judged.prerequisites.count, 3)
        XCTAssertTrue(judged.prerequisites.contains { $0.contains("Xcode") })
        XCTAssertTrue(judged.prerequisites.contains { $0.contains("Developer Mode") })
    }

    func testMacRoutesRejectAContradictoryNoComputerAnswer() {
        let facts = DeviceFacts(
            iosMajorVersion: 17, hasComputer: false, hasMacWithXcode: true,
            hasAppleID: true, hasDeveloperMode: true, account: .paid)

        for route in [InstallationRouteID.developmentBuild, .testFlight] {
            let assessment = FirstInstallationEvaluator.assess(route, facts)
            guard case let .missingPrerequisites(labels) = assessment.availability else {
                return XCTFail("\(route.rawValue) must not be available when no computer is reachable")
            }
            XCTAssertEqual(labels, ["a Mac with Xcode"])
        }
    }

    func testMacRouteStaysUndeterminedUntilComputerAvailabilityIsKnown() {
        let facts = DeviceFacts(
            iosMajorVersion: 17, hasComputer: nil, hasMacWithXcode: true,
            hasAppleID: true, hasDeveloperMode: true, account: .free)
        let assessment = FirstInstallationEvaluator.assess(.developmentBuild, facts)
        guard case let .undetermined(labels) = assessment.availability else {
            return XCTFail("an unknown computer answer must not be treated as available")
        }
        XCTAssertEqual(labels, ["a Mac with Xcode"])
    }

    func testChangingOneFactChangesTheVerdict() {
        var facts = DeviceFacts(
            iosMajorVersion: 17, hasComputer: false, account: .free,
            hasExistingSignerApp: false)
        guard case .blocked = FirstInstallationEvaluator.assess(facts) else {
            return XCTFail("expected a refusal")
        }
        facts.hasExistingSignerApp = true
        facts.hasInstallablePackage = true
        guard case let .installable(assessment) = FirstInstallationEvaluator.assess(facts) else {
            return XCTFail("one changed fact must change the verdict")
        }
        XCTAssertEqual(assessment.route, .onDeviceSignerHandoff)
    }
}
