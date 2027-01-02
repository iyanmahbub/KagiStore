//
//  UnifiedInstallEngineTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

private struct TestRoute: InstallMethodAdapter {
    let route: InstallationRouteID
    let stage: InstallRouteStage
    let handoff: InstallHandoffCapability
    let verdict: InstallMethodVerdict

    func assess(_ package: InstallMethodPackage, facts: DeviceFacts) -> InstallMethodVerdict {
        verdict
    }

    func handoffURL(for package: InstallMethodPackage, facts: DeviceFacts) async throws -> URL? {
        nil
    }
}

final class UnifiedInstallEngineTests: XCTestCase {
    private let digest = String(repeating: "a", count: 64)

    private func package(digest: String? = nil) -> InstallMethodPackage {
        InstallMethodPackage(
            bundleIdentifier: "com.example.app", version: "1.0", build: "1",
            sha256: digest ?? self.digest)
    }

    private func handoff(
        _ interface: InstallHandoffInterface, sends: Bool = true
    ) -> InstallHandoffCapability {
        InstallHandoffCapability(
            interface: interface, sendsPackage: sends, returnsPackage: false)
    }

    private func shareSheetRoute(
        _ route: InstallationRouteID = .onDeviceSignerHandoff,
        verdict: InstallMethodVerdict = .ready
    ) -> TestRoute {
        TestRoute(
            route: route, stage: .first, handoff: handoff(.shareSheet), verdict: verdict)
    }

    // MARK: - Compatibility and capability evaluation

    func testAReadyRouteProducesAPlan() throws {
        let engine = UnifiedInstallEngine(
            adapters: [shareSheetRoute()],
            facts: DeviceFacts(iosMajorVersion: 18, hasComputer: false))
        let plan = try engine.plan(package()).get()
        XCTAssertEqual(plan.chosen.route, .onDeviceSignerHandoff)
        XCTAssertEqual(plan.environment, .computerless)
        XCTAssertFalse(plan.notices.isEmpty)
    }

    func testAnUnmeasuredPackageIsRefusedBeforeAnyRouteIsOffered() {
        let engine = UnifiedInstallEngine(
            adapters: [shareSheetRoute()], facts: DeviceFacts(iosMajorVersion: 18))
        let result = engine.plan(package(digest: ""))
        guard case .failure(.packageUnmeasured) = result else {
            return XCTFail("a package with no digest must not be planned")
        }
    }

    func testAStageThisBuildCannotPerformMarksItsRouteUnsupported() {
        let engine = UnifiedInstallEngine(
            adapters: [
                TestRoute(
                    route: .directDeviceInstall, stage: .subsequent,
                    handoff: handoff(.deviceTransport), verdict: .ready)
            ],
            providers: InstallProviderSet(providers: []),
            facts: DeviceFacts(iosMajorVersion: 18))
        let assessment = engine.discover(package()).first
        guard case .unsupported(stage: .transport) = assessment?.decision else {
            return XCTFail("a route needing an absent stage must be unsupported")
        }
        XCTAssertNotNil(assessment?.remedy)
    }

    func testRoutesAreOrderedByEnvironmentThenStage() {
        let engine = UnifiedInstallEngine(
            adapters: [
                TestRoute(
                    route: .developmentBuild, stage: .first,
                    handoff: handoff(.xcode), verdict: .ready),
                shareSheetRoute(),
            ],
            facts: DeviceFacts(iosMajorVersion: 18))
        let discovered = engine.discover(package())
        XCTAssertEqual(discovered.first?.environment, .computerless)
        XCTAssertEqual(discovered.last?.environment, .computerBased)
    }

    // MARK: - Selection

    func testAPreferredEnvironmentWinsWhenSeveralRoutesAreReady() throws {
        let engine = UnifiedInstallEngine(
            adapters: [
                shareSheetRoute(),
                TestRoute(
                    route: .developmentBuild, stage: .first,
                    handoff: handoff(.xcode), verdict: .ready),
            ],
            facts: DeviceFacts(iosMajorVersion: 18))
        let plan = try engine.plan(package(), preferring: .computerBased).get()
        XCTAssertEqual(plan.environment, .computerBased)
    }

    func testEveryRouteBlockedReportsTheMissingItems() {
        let engine = UnifiedInstallEngine(
            adapters: [
                shareSheetRoute(verdict: .missing(["a signing app on this device"])),
                TestRoute(
                    route: .exportIPA, stage: .subsequent,
                    handoff: handoff(.files), verdict: .missing(["a certificate"])),
            ],
            facts: DeviceFacts(iosMajorVersion: 18))
        guard case .failure(.everyRouteBlocked(let reasons)) = engine.plan(package()) else {
            return XCTFail("blocked routes must report why")
        }
        XCTAssertEqual(reasons.count, 2)
        XCTAssertTrue(reasons.contains { $0.contains("signing app") })
    }

    func testNoAdaptersRefuseWithNoRouteApplicable() {
        let engine = UnifiedInstallEngine(adapters: [], facts: DeviceFacts(iosMajorVersion: 18))
        guard case .failure(.noRouteApplicable) = engine.plan(package()) else {
            return XCTFail("no adapters means no route")
        }
    }

    func testARefusedRouteIsNeverUsedAsAFallback() {
        let engine = UnifiedInstallEngine(
            adapters: [shareSheetRoute()],
            facts: DeviceFacts(iosMajorVersion: 18))
        let plan = engine.plan(package())
        guard case .success(let value) = plan else { return XCTFail("expected a plan") }
        XCTAssertTrue(value.fallbacks.isEmpty)
    }

    // MARK: - Safe fallback

    func testAFallbackIsOfferedWhenTheUserSaidAComputerIsAvailable() throws {
        let engine = UnifiedInstallEngine(
            adapters: [
                shareSheetRoute(),
                TestRoute(
                    route: .pairingFileImport, stage: .first,
                    handoff: handoff(.pairingImport, sends: false),
                    verdict: .missing(["an imported pairing record"])),
            ],
            facts: DeviceFacts(iosMajorVersion: 18, hasComputer: true))
        let plan = try engine.plan(package()).get()
        XCTAssertEqual(plan.fallbacks.count, 1)
        XCTAssertEqual(plan.fallbacks.first?.environment, .computerAssisted)
    }

    func testAComputerBasedFallbackIsNotOfferedWithoutAComputer() throws {
        let engine = UnifiedInstallEngine(
            adapters: [
                shareSheetRoute(),
                TestRoute(
                    route: .developmentBuild, stage: .first,
                    handoff: handoff(.xcode), verdict: .missing(["an Xcode build"])),
            ],
            facts: DeviceFacts(iosMajorVersion: 18, hasComputer: false))
        let plan = try engine.plan(package()).get()
        XCTAssertTrue(plan.fallbacks.isEmpty)
    }

    // MARK: - Obstacles and recovery

    func testObstaclesNameTheirStageAndNextStep() {
        XCTAssertEqual(InstallObstacle.missingPairingRecord.stage, .pairing)
        XCTAssertEqual(InstallObstacle.expiredPairingRecord.stage, .pairing)
        XCTAssertTrue(
            InstallObstacle.expiredPairingRecord.nextSteps.joined().contains("expired"))
        XCTAssertEqual(InstallObstacle.transportUnavailable.stage, .transport)
        XCTAssertEqual(InstallObstacle.twoFactorRejected.stage, .authentication)
        XCTAssertTrue(
            InstallObstacle.authenticationRequired(step: "verify the code")
                .nextSteps.joined().contains("verify the code"))
        XCTAssertEqual(InstallObstacle.missingSigningIdentity.stage, .signing)
        XCTAssertEqual(InstallObstacle.missingProfile.stage, .signing)
        XCTAssertTrue(
            InstallObstacle.invalidSignature("CMS digest mismatch").nextSteps.joined()
                .contains("CMS digest mismatch"))
        XCTAssertEqual(InstallObstacle.unsupportedCapability("no tunnel").stage, .installation)
        XCTAssertEqual(InstallObstacle.cancelled.stage, .recovery)
        XCTAssertEqual(InstallObstacle.timedOut(seconds: 30).stage, .recovery)
        XCTAssertTrue(InstallObstacle.cancelled.nextSteps.joined().contains("Cancelled"))
    }

    // MARK: - Truthful state

    func testPreparedAndHandedOffAreNotInstalled() {
        let prepared = InstallEvidence.prepared(URL(fileURLWithPath: "/tmp/KagiStore.ipa")).report
        XCTAssertFalse(prepared.isInstalled)
        XCTAssertEqual(prepared.state, .prepared)
        let handedOff = InstallEvidence.handedOff(.shareSheet).report
        XCTAssertFalse(handedOff.isInstalled)
        XCTAssertEqual(handedOff.state, .awaitingDeviceEvidence)
        XCTAssertTrue(handedOff.detail.contains("not an installation"))
        XCTAssertFalse(InstallEvidence.none.report.isInstalled)
    }

    func testOnlyADeviceReportIsInstalled() {
        let reported = InstallEvidence.deviceReported(
            bundleIdentifier: "com.example.app", version: "1.0"
        ).report
        XCTAssertTrue(reported.isInstalled)
        XCTAssertEqual(reported.state, .installed)
    }

    // MARK: - Provider set

    func testTheShippedProvidersDeclareEveryStage() {
        let providers = InstallProviderSet.current
        for stage in InstallProviderStage.allCases {
            XCTAssertNotEqual(providers.availability(for: stage), .unavailable, stage.rawValue)
            XCTAssertNotNil(providers.detail(for: stage))
        }
        XCTAssertEqual(providers.environment, .computerAssisted)
    }

    func testAnEmptyProviderSetPerformsNothing() {
        let providers = InstallProviderSet(providers: [])
        XCTAssertEqual(providers.availability(for: .transport), .unavailable)
        XCTAssertTrue(providers.declaredStages.isEmpty)
    }
}
