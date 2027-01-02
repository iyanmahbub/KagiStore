//
//  AutoSigningPlanTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest

@testable import KagiStoreKit

/// The router's decision has to be explainable without a package on disk, so it is
/// tested as a value: given a request shape, which backend, in which order, and why.
final class AutoSigningPlanTests: XCTestCase {
    func testPlainRequestTakesTheShortestAvailablePath() {
        let plan = AutoSigningPlan.plan(for: .init(hasPayloads: false, hasNestedTargets: false))
        #if canImport(Security)
            XCTAssertEqual(plan.backend, .native)
        #else
            XCTAssertEqual(plan.backend, .standard)
        #endif
        XCTAssertTrue(plan.chain.first == plan.backend)
        XCTAssertEqual(Set(plan.chain), Set([.core, .native, .standard]))
        XCTAssertFalse(plan.reasons.isEmpty)
    }

    func testMainOnlyProfileAssignmentDoesNotForceCoreRouting() {
        XCTAssertFalse(
            AutoSigningPlan.hasNestedTargets(
                profileAssignmentCount: 1, extensionProfileCount: 0))
        XCTAssertTrue(
            AutoSigningPlan.hasNestedTargets(
                profileAssignmentCount: 2, extensionProfileCount: 1))
        XCTAssertTrue(
            AutoSigningPlan.hasNestedTargets(
                profileAssignmentCount: 0, extensionProfileCount: 1))
        XCTAssertFalse(
            AutoSigningPlan.hasNestedTargets(
                profileAssignmentCount: 0, extensionProfileCount: 0))
    }

    func testTweakPayloadsRouteToTheHookPipeline() {
        let plan = AutoSigningPlan.plan(for: .init(hasPayloads: true, hasNestedTargets: false))
        XCTAssertEqual(plan.backend, .core)
        XCTAssertEqual(plan.chain.first, .core)
        XCTAssertTrue(plan.summary.contains("tweak payloads"))
    }

    func testNestedTargetsRouteToTheBackendThatBindsProfilesPerTarget() {
        let plan = AutoSigningPlan.plan(for: .init(hasPayloads: false, hasNestedTargets: true))
        XCTAssertEqual(plan.backend, .core)
        XCTAssertTrue(plan.summary.contains("per-target profile binding"))
    }

    func testTheChainNeverRepeatsABackendAndAlwaysStartsWithTheChoice() {
        for backend in [SigningBackendSelection.core, .native, .standard] {
            let chain = AutoSigningPlan.fallbackChain(after: backend)
            XCTAssertEqual(chain.first, backend)
            XCTAssertEqual(Set(chain).count, chain.count)
            XCTAssertEqual(chain.count, 3)
        }
    }

    func testTheRouterDeclaresEveryCapabilityItsEnginesDo() {
        let auto = SigningBackendSelection.auto.makeSigner()
        XCTAssertEqual(auto.id, .auto)
        XCTAssertEqual(auto.displayName, "Auto")
        XCTAssertEqual(
            auto.capabilities,
            CoreSigner().capabilities.union(StandardSigner().capabilities)
                .union(NativeSigner().capabilities))
    }

    func testAutoIsSatisfiedWhenSomeEngineIs() {
        XCTAssertTrue(SigningCompatibility.supports(.auto, required: [.tweakInjection]))
        XCTAssertTrue(SigningCompatibility.supports(.auto, required: .baseline))
        XCTAssertFalse(
            SigningCompatibility.supports(
                .auto,
                required: SigningCapabilities(rawValue: 1 << 30)))
    }

    func testAutoDoesNotRetryAnUnclassifiedRuntimeFailure() async {
        actor Calls {
            var values: [SigningBackendSelection] = []
            func add(_ value: SigningBackendSelection) { values.append(value) }
            func snapshot() -> [SigningBackendSelection] { values }
        }
        let calls = Calls()
        let result = SigningResult(
            outputURL: URL(fileURLWithPath: "/tmp/auto-router-test.ipa"),
            bundleIdentifier: "com.example.auto",
            signedImageCount: 1,
            profileUUID: "profile",
            duration: 0)
        let plan = AutoSigningPlan(
            backend: .native,
            chain: [.native, .core, .standard],
            required: .baseline,
            reasons: [])
        do {
            _ = try await AutoSigner.execute(plan: plan) { backend in
                await calls.add(backend)
                if backend == .native {
                    throw StoreError.signingFailed("ambiguous execution failure")
                }
                return result
            }
            XCTFail("An unclassified failure must be terminal")
        } catch let failure as SigningRunFailure {
            XCTAssertEqual(failure.executedBackend, .native)
            XCTAssertEqual(failure.attemptedBackends, [.auto, .native])
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        let attempted = await calls.snapshot()
        XCTAssertEqual(attempted, [.native])
    }

    func testAutoContinuesOnlyAfterExplicitPreExecutionRejection() async throws {
        actor Calls {
            var values: [SigningBackendSelection] = []
            func add(_ value: SigningBackendSelection) { values.append(value) }
            func snapshot() -> [SigningBackendSelection] { values }
        }
        let calls = Calls()
        let result = SigningResult(
            outputURL: URL(fileURLWithPath: "/tmp/auto-router-test.ipa"),
            bundleIdentifier: "com.example.auto",
            signedImageCount: 1,
            profileUUID: "profile",
            duration: 0)
        let plan = AutoSigningPlan(
            backend: .native,
            chain: [.native, .core, .standard],
            required: .baseline,
            reasons: [])
        let execution = try await AutoSigner.execute(plan: plan) { backend in
            await calls.add(backend)
            if backend == .native {
                throw SigningRunFailure(
                    attemptedBackends: [.native],
                    failures: ["capability negotiation rejected before execution"])
            }
            return result
        }
        XCTAssertEqual(execution.backend, .core)
        let attempted = await calls.snapshot()
        XCTAssertEqual(attempted, [.native, .core])
    }

    func testEverySelectionHasAUserFacingSummary() {
        for selection in SigningBackendSelection.allCases {
            XCTAssertFalse(selection.summary.isEmpty, selection.rawValue)
        }
    }
}
