//
//  SignerSelectorTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// Signer selection, capability tables, and the fail-closed rule.
final class SignerSelectorTests: XCTestCase {
    private let baseline: SigningCapabilities = .baseline

    func testDefaultSelectionIsCoreForBaseline() throws {
        let signer = try SignerSelector().select(
            required: baseline, configuration: .default)
        XCTAssertEqual(signer.id, .core)
    }

    func testInjectionResolvesToASignerThatDeclaresIt() throws {
        var required = baseline
        required.insert(.tweakInjection)
        let signer = try SignerSelector().select(
            required: required, configuration: .default)
        XCTAssertEqual(signer.id, .core)
        XCTAssertTrue(signer.supports(required))
    }

    func testDeepVerificationResolvesToTheHybridThatDeliversIt() throws {
        // Core is preferred, and Standard also declares deep verification
        // because its production pipeline runs the same strict signature verifier.
        var required = baseline
        required.insert(.deepVerification)
        let signer = try SignerSelector().select(
            required: required, configuration: .default)
        XCTAssertEqual(signer.id, .core)
        XCTAssertTrue(signer.supports(required))
    }

    func testExplicitStandardSelectionSatisfiesItsRealDeepVerificationCapability() throws {
        var required = baseline
        required.insert(.deepVerification)
        let signer = try SignerSelector().select(
            required: required,
            configuration: SigningConfiguration(selection: .standard, allowFallback: false))
        XCTAssertEqual(signer.id, .standard)
    }

    func testUnknownCapabilityFailsClosed() {
        let impossible = SigningCapabilities(rawValue: 1 << 20)
        XCTAssertThrowsError(
            try SignerSelector().select(
                required: impossible, configuration: .default)
        ) { error in
            guard case StoreError.noCompatibleSigner(let detail) = error else {
                return XCTFail("expected noCompatibleSigner, got \(error)")
            }
            XCTAssertTrue(detail.contains("0x100000"), "unknown bits must be explicit")
        }
    }

    func testExplicitBackendSelectionPathsRemainDistinct() throws {
        for selection in [SigningBackendSelection.core, .standard, .native] {
            let signer = try SignerSelector().select(
                required: baseline,
                configuration: SigningConfiguration(
                    selection: selection, allowFallback: false))
            XCTAssertEqual(signer.id, selection)
        }
    }

    func testExplicitSelectionWithoutFallbackFailsClosed() {
        let configuration = SigningConfiguration(
            selection: .standard,
            allowFallback: false)
        var required = baseline
        required.insert(.tweakInjection)  // Standard declares no injection
        XCTAssertThrowsError(
            try SignerSelector().select(
                required: required, configuration: configuration))
    }

    func testUnsupportedExplicitSelectionResolvesCapabilityFallbackBeforeRun() throws {
        let configuration = SigningConfiguration(
            selection: .standard,
            allowFallback: true)
        var required = baseline
        required.insert(.tweakInjection)
        let signer = try SignerSelector().select(
            required: required, configuration: configuration)
        XCTAssertEqual(signer.id, .core)
    }

    func testStandardDeclaresNoInjectionCapability() {
        XCTAssertFalse(
            SigningCompatibility.supports(
                .standard, required: [.tweakInjection]))
        XCTAssertTrue(
            SigningCompatibility.supports(
                .core, required: [.tweakInjection]))
    }

    func testCapabilityTableCoversEveryConcreteSigner() {
        for id in [SigningBackendSelection.core, .standard, .native, .auto] {
            XCTAssertFalse(
                SigningCompatibility.capabilities(of: id).isEmpty,
                "\(id.displayName) must declare capabilities")
        }
        XCTAssertEqual(SigningBackendSelection.allCases, [.auto, .core, .standard, .native])
        XCTAssertNil(SigningBackendSelection(rawValue: "automatic"))
        XCTAssertEqual(SigningBackendSelection.fromStoredValue("automatic"), .auto)
        XCTAssertNil(SigningBackendSelection.fromStoredValue("futureBackend"))
    }

    func testCandidatesFollowSelectionAndFallbackRules() throws {
        // The default Core selection resolves one backend before execution.
        XCTAssertEqual(
            try SignerSelector.candidates(
                required: baseline,
                configuration: .default),
            [.core])

        // An explicit choice without fallback tries exactly that backend.
        let closed = SigningConfiguration(selection: .native, allowFallback: false)
        XCTAssertEqual(
            try SignerSelector.candidates(required: baseline, configuration: closed),
            [.native])

        // An explicit choice that cannot run the request fails closed…
        var injected = baseline
        injected.insert(.tweakInjection)
        let strict = SigningConfiguration(selection: .standard, allowFallback: false)
        XCTAssertThrowsError(
            try SignerSelector.candidates(required: injected, configuration: strict))

        // Capability fallback chooses one backend before execution; it is
        // not a runtime retry plan after authorization or signing begins.
        let loose = SigningConfiguration(selection: .standard, allowFallback: true)
        XCTAssertEqual(
            try SignerSelector.candidates(required: injected, configuration: loose),
            [.core])

        // A capable explicit choice remains the sole execution candidate,
        // even when capability fallback is enabled.
        let leading = SigningConfiguration(selection: .native, allowFallback: true)
        XCTAssertEqual(
            try SignerSelector.candidates(required: baseline, configuration: leading),
            [.native])
    }

    func testCoreFallbackRequiresAnExplicitOptInAndDoesNotRetryFailures() {
        let unsupported = SigningCapabilities(rawValue: 1 << 20)
        XCTAssertFalse(SigningCompatibility.supports(.core, required: unsupported))
        XCTAssertFalse(SigningCompatibility.supports(.core, required: unsupported, allowFallback: true))
        XCTAssertFalse(SigningConfiguration().allowFallback)
        XCTAssertFalse(SigningPreset(name: "Default").allowFallback)
        XCTAssertFalse(StoreConfiguration().allowSigningFallback)
    }

    func testSigningReportRecordsSelectedAndExecutedEngineSeparately() {
        let report = SigningReport(
            backendID: "core",
            backendDisplayName: "Core",
            executedBackendID: "native",
            executedBackendDisplayName: "Native",
            signedImages: 3,
            durationSeconds: 1.25)
        XCTAssertTrue(report.summary.contains("Core selected; Native executed"))
        XCTAssertEqual(report.backendID, "core")
        XCTAssertEqual(report.executedBackendID, "native")
    }

    func testCapabilitiesMatchActualEngineOperations() {
        XCTAssertTrue(CoreSigner().supports([.tweakInjection]))
        XCTAssertTrue(NativeSigner().supports([.tweakInjection]))
        XCTAssertFalse(StandardSigner().supports([.tweakInjection]))
        XCTAssertTrue(CoreSigner().supports([.deepVerification]))
        XCTAssertTrue(NativeSigner().supports([.deepVerification]))
        XCTAssertTrue(StandardSigner().supports([.deepVerification]))
        XCTAssertTrue(CoreSigner().supports([.deterministicPlanning, .artifactBoundaryValidation]))
        XCTAssertFalse(NativeSigner().supports([.deterministicPlanning]))
        XCTAssertFalse(StandardSigner().supports([.artifactBoundaryValidation]))
    }

    func testRunFailureRetainsAttemptedBackendsAndActionableDiagnostics() {
        let failure = SigningRunFailure(
            attemptedBackends: [.core],
            executedBackend: .native,
            failures: ["Core failed: profile did not authorize the entitlement"])
        XCTAssertTrue(failure.localizedDescription.contains("Core"))
        XCTAssertTrue(failure.localizedDescription.contains("Native executed"))
        XCTAssertTrue(failure.localizedDescription.contains("profile did not authorize"))
        XCTAssertEqual(failure.attemptedBackends, [.core])
        XCTAssertNotNil(failure.recoverySuggestion)
    }

    func testExplicitSignerInstancesMatchTheirSelection() {
        XCTAssertEqual(CoreSigner().id, .core)
        XCTAssertEqual(StandardSigner().id, .standard)
        XCTAssertEqual(NativeSigner().id, .native)
        XCTAssertTrue(NativeSigner().supports([.deepVerification]))
        XCTAssertTrue(StandardSigner().supports([.deepVerification]))
    }
}
