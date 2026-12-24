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

    func testAutomaticWalkPrefersCoreForBaseline() throws {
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
        // Core runs Native first, so the preference walk may satisfy
        // deep verification with the hybrid; the requirement itself
        // must still be declared by whoever is picked.
        var required = baseline
        required.insert(.deepVerification)
        let signer = try SignerSelector().select(
            required: required, configuration: .default)
        XCTAssertEqual(signer.id, .core)
        XCTAssertTrue(signer.supports(required))
    }

    func testUnknownCapabilityFailsClosed() {
        let impossible = SigningCapabilities(rawValue: 1 << 20)
        XCTAssertThrowsError(
            try SignerSelector().select(
                required: impossible, configuration: .default)
        ) { error in
            guard case StoreError.noCompatibleSigner = error else {
                return XCTFail("expected noCompatibleSigner, got \(error)")
            }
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

    func testExplicitSelectionFallsBackWhenAllowed() throws {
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
        for id in [SigningBackendSelection.core, .standard, .native] {
            XCTAssertFalse(
                SigningCompatibility.capabilities(of: id).isEmpty,
                "\(id.displayName) must declare capabilities")
        }
        XCTAssertTrue(SigningCompatibility.capabilities(of: .automatic).isEmpty)
    }

    func testCandidatesFollowSelectionAndFallbackRules() throws {
        // The automatic walk tries every compatible backend in order.
        XCTAssertEqual(
            try SignerSelector.candidates(
                required: baseline,
                configuration: .default),
            [.core, .standard, .native])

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

        // …and walks the compatible backends when fallback is allowed.
        let loose = SigningConfiguration(selection: .standard, allowFallback: true)
        XCTAssertEqual(
            try SignerSelector.candidates(required: injected, configuration: loose),
            [.core, .native])

        // With fallback, a capable explicit choice still leads.
        let leading = SigningConfiguration(selection: .native, allowFallback: true)
        XCTAssertEqual(
            try SignerSelector.candidates(required: baseline, configuration: leading),
            [.native, .core, .standard])
    }

    func testRuntimeFallbackIsOptInAndRejectsSecurityOrVerificationFailures() {
        XCTAssertTrue(
            SignerSelector.permitsFallback(
                after: EligibleSignerFallbackError(message: "Native engine unavailable before staging")))
        XCTAssertFalse(SignerSelector.permitsFallback(after: StoreError.profileUnavailable("team mismatch")))
        XCTAssertFalse(SignerSelector.permitsFallback(after: StoreError.signingFailed("signature verification failed")))
        XCTAssertFalse(SignerSelector.permitsFallback(after: StoreError.cancelled))
        XCTAssertFalse(SignerSelector.permitsFallback(after: CancellationError()))
    }

    func testRunFailureRetainsAttemptedBackendsAndActionableDiagnostics() {
        let failure = SigningRunFailure(
            attemptedBackends: [.standard, .native],
            failures: [
                "Standard failed: unsupported injection",
                "Native failed: profile did not authorize the entitlement",
            ])
        XCTAssertTrue(failure.localizedDescription.contains("Standard → Native"))
        XCTAssertTrue(failure.localizedDescription.contains("profile did not authorize"))
        XCTAssertEqual(failure.attemptedBackends, [.standard, .native])
        XCTAssertNotNil(failure.recoverySuggestion)
    }

    func testExplicitSignerInstancesMatchTheirSelection() {
        XCTAssertEqual(CoreSigner().id, .core)
        XCTAssertEqual(StandardSigner().id, .standard)
        XCTAssertEqual(NativeSigner().id, .native)
        XCTAssertTrue(NativeSigner().supports([.deepVerification]))
        XCTAssertFalse(StandardSigner().supports([.deepVerification]))
    }
}
