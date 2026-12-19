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

    func testDeepVerificationResolvesToNative() throws {
        var required = baseline
        required.insert(.deepVerification)
        let signer = try SignerSelector().select(
            required: required, configuration: .default)
        XCTAssertEqual(signer.id, .native)
        XCTAssertTrue(signer.supports(required))
    }

    func testUnknownCapabilityFailsClosed() {
        let impossible = SigningCapabilities(rawValue: 1 << 20)
        XCTAssertThrowsError(
            try SignerSelector().select(
                required: impossible, configuration: .default)) { error in
            guard case StoreError.noCompatibleSigner = error else {
                return XCTFail("expected noCompatibleSigner, got \(error)")
            }
        }
    }

    func testExplicitSelectionWithoutFallbackFailsClosed() {
        let configuration = SigningConfiguration(selection: .standard,
                                                 allowFallback: false)
        var required = baseline
        required.insert(.tweakInjection)  // Standard declares no injection
        XCTAssertThrowsError(
            try SignerSelector().select(
                required: required, configuration: configuration))
    }

    func testExplicitSelectionFallsBackWhenAllowed() throws {
        let configuration = SigningConfiguration(selection: .standard,
                                                 allowFallback: true)
        var required = baseline
        required.insert(.tweakInjection)
        let signer = try SignerSelector().select(
            required: required, configuration: configuration)
        XCTAssertEqual(signer.id, .core)
    }

    func testStandardDeclaresNoInjectionCapability() {
        XCTAssertFalse(SigningCompatibility.supports(
            .standard, required: [.tweakInjection]))
        XCTAssertTrue(SigningCompatibility.supports(
            .core, required: [.tweakInjection]))
    }

    func testCapabilityTableCoversEveryConcreteSigner() {
        for id in [SigningBackendSelection.core, .standard, .native] {
            XCTAssertFalse(SigningCompatibility.capabilities(of: id).isEmpty,
                           "\(id.displayName) must declare capabilities")
        }
        XCTAssertTrue(SigningCompatibility.capabilities(of: .automatic).isEmpty)
    }

    func testExplicitSignerInstancesMatchTheirSelection() {
        XCTAssertEqual(CoreSigner().id, .core)
        XCTAssertEqual(StandardSigner().id, .standard)
        XCTAssertEqual(NativeSigner().id, .native)
        XCTAssertTrue(NativeSigner().supports([.deepVerification]))
        XCTAssertFalse(StandardSigner().supports([.deepVerification]))
    }
}
