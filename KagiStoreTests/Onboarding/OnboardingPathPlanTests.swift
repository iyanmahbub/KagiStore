//
//  OnboardingPathPlanTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest

@testable import KagiStore
import KagiStoreKit

/// The first-launch path is decided from the system version, and the wizard may
/// not walk a user down a flow that cannot finish.
final class OnboardingPathPlanTests: XCTestCase {
    func testIOSTwentySevenOffersWorkingFallbackRoutes() {
        let plan = OnboardingPathPlan(iOSVersionMajor: 27, minor: 0)
        XCTAssertEqual(plan.path, .selfPairing)
        XCTAssertTrue(plan.steps.contains(.selfPairing))
        XCTAssertTrue(plan.steps.contains(.pairingFile))
        XCTAssertTrue(plan.steps.contains(.certificateOnly))
        XCTAssertTrue(plan.isSupported)
        XCTAssertNil(plan.blockedExplanation)
    }

    func testTheOlderEraGetsTheRecordOrCertificateRoute() {
        for version in [(17, 4), (18, 2), (26, 9)] {
            let plan = OnboardingPathPlan(iOSVersionMajor: version.0, minor: version.1)
            XCTAssertEqual(plan.path, .pairingFileOrCertificate, "\(version)")
            XCTAssertTrue(plan.steps.contains(.pairingFile))
            XCTAssertTrue(plan.steps.contains(.certificateOnly))
        }
    }

    func testOlderVersionsAreToldRatherThanWalked() {
        let plan = OnboardingPathPlan(iOSVersionMajor: 17, minor: 3)
        XCTAssertEqual(plan.path, .unsupported)
        XCTAssertFalse(plan.isSupported)
        XCTAssertNotNil(plan.blockedExplanation)
    }

    func testEveryPathStartsAndEndsTheSameWay() {
        for plan in [
            OnboardingPathPlan(iOSVersionMajor: 27, minor: 1),
            OnboardingPathPlan(iOSVersionMajor: 20, minor: 0),
            OnboardingPathPlan(iOSVersionMajor: 12, minor: 0),
        ] {
            XCTAssertEqual(plan.firstStep, .welcome)
            XCTAssertEqual(plan.steps.last, .finish)
        }
    }

    func testInterruptedWizardResumesOnlyWithinTheCurrentPath() {
        let current = OnboardingPathPlan(iOSVersionMajor: 27, minor: 0)
        XCTAssertEqual(
            current.resumedStep(savedRawValue: "pairingFile", fallback: .welcome),
            .pairingFile)
        XCTAssertEqual(
            current.resumedStep(savedRawValue: "not-a-step", fallback: .welcome),
            .welcome)

        let older = OnboardingPathPlan(iOSVersionMajor: 20, minor: 0)
        XCTAssertEqual(
            older.resumedStep(savedRawValue: "selfPairing", fallback: .welcome),
            .welcome)
        XCTAssertEqual(
            older.resumedStep(savedRawValue: nil, fallback: .welcome),
            .welcome)
    }

    func testContinuingWalksForwardsAndStopsAtTheEnd() {
        let plan = OnboardingPathPlan(iOSVersionMajor: 27, minor: 0)
        XCTAssertEqual(plan.step(after: .welcome), .devicePath)
        XCTAssertEqual(plan.step(after: .account), .transferServer)
        XCTAssertEqual(plan.step(after: .selfPairing), .pairingFile)
        XCTAssertNil(plan.step(after: .finish))
    }

    func testProgressIsMonotonic() {
        let plan = OnboardingPathPlan(iOSVersionMajor: 20, minor: 0)
        let fractions = plan.steps.map(plan.completedFraction(at:))
        XCTAssertEqual(fractions, fractions.sorted())
        XCTAssertEqual(fractions.first, 0)
        XCTAssertLessThan(fractions.last ?? 0, 1)
    }

    func testTheCountdownOnlyAppearsWhenThereIsACode() {
        let selfPairing = OnboardingPathPlan(iOSVersionMajor: 27, minor: 0)
        XCTAssertTrue((selfPairing.codeCountdownText(nil) ?? "").contains("not connected"))
        let older = OnboardingPathPlan(iOSVersionMajor: 20, minor: 0)
        XCTAssertNil(older.codeCountdownText(nil))
    }

    func testTheUnsupportedVersionNamesTheFloor() {
        let plan = OnboardingPathPlan(iOSVersionMajor: 16, minor: 4)
        let text = plan.blockedExplanation ?? ""
        XCTAssertTrue(text.contains("17.4"), text)
    }

    func testLoopbackFilesAreTheOnesTheAppUses() {
        let files = OnboardingPathPlan.loopbackFiles()
        XCTAssertEqual(files.map(\.name), ["Loopback.yaml", "Loopback.conf"])
        XCTAssertTrue(files[0].text.contains("mixed-port: 51820"))
        XCTAssertTrue(files[1].text.contains("ListenPort = 51820"))
    }

    func testTheTransportPlanNamesItsRefusals() {
        let plan = OnboardingPathPlan(iOSVersionMajor: 20, minor: 0)
        let decision = plan.transportPlan(DeviceTransportRouter.Evidence.none)
        XCTAssertTrue(decision.isEmpty)
        XCTAssertFalse(decision.refusals.isEmpty)
    }
}
