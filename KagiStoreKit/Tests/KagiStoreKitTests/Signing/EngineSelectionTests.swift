import XCTest
@testable import KagiStoreKit

/// Engine selection, capability tables, and the fail-closed rule.
final class EngineSelectionTests: XCTestCase {
    private let baseline: SigningCapabilities = .baseline

    func testAutomaticWalkPrefersCoreForBaseline() throws {
        let engine = try AutomaticSelection().select(
            required: baseline, configuration: .default)
        XCTAssertEqual(engine.id, .core)
    }

    func testInjectionResolvesToAnEngineThatDeclaresIt() throws {
        var required = baseline
        required.insert(.tweakInjection)
        let engine = try AutomaticSelection().select(
            required: required, configuration: .default)
        XCTAssertEqual(engine.id, .core)
        XCTAssertTrue(engine.supports(required))
    }

    func testDeepVerificationResolvesToNative() throws {
        var required = baseline
        required.insert(.deepVerification)
        let engine = try AutomaticSelection().select(
            required: required, configuration: .default)
        XCTAssertEqual(engine.id, .native)
        XCTAssertTrue(engine.supports(required))
    }

    func testUnknownCapabilityFailsClosed() {
        let impossible = SigningCapabilities(rawValue: 1 << 20)
        XCTAssertThrowsError(
            try AutomaticSelection().select(
                required: impossible, configuration: .default)) { error in
            guard case StoreError.noCompatibleEngine = error else {
                return XCTFail("expected noCompatibleEngine, got \(error)")
            }
        }
    }

    func testExplicitSelectionWithoutFallbackFailsClosed() {
        let configuration = SigningConfiguration(selection: .standard,
                                                 allowFallback: false)
        var required = baseline
        required.insert(.tweakInjection)  // Standard declares no injection
        XCTAssertThrowsError(
            try AutomaticSelection().select(
                required: required, configuration: configuration))
    }

    func testExplicitSelectionFallsBackWhenAllowed() throws {
        let configuration = SigningConfiguration(selection: .standard,
                                                 allowFallback: true)
        var required = baseline
        required.insert(.tweakInjection)
        let engine = try AutomaticSelection().select(
            required: required, configuration: configuration)
        XCTAssertEqual(engine.id, .core)
    }

    func testStandardDeclaresNoInjectionCapability() {
        XCTAssertFalse(EngineCompatibility.supports(
            .standard, required: [.tweakInjection]))
        XCTAssertTrue(EngineCompatibility.supports(
            .core, required: [.tweakInjection]))
    }

    func testCapabilityTableCoversEveryConcreteEngine() {
        for id in [EngineSelection.core, .standard, .native] {
            XCTAssertFalse(EngineCompatibility.capabilities(of: id).isEmpty,
                           "\(id.displayName) must declare capabilities")
        }
        XCTAssertTrue(EngineCompatibility.capabilities(of: .automatic).isEmpty)
    }

    func testExplicitEngineInstancesMatchTheirSelection() {
        XCTAssertEqual(CoreSigningEngine().id, .core)
        XCTAssertEqual(StandardSigningEngine().id, .standard)
        XCTAssertEqual(NativeSigningEngine().id, .native)
        XCTAssertTrue(NativeSigningEngine().supports([.deepVerification]))
        XCTAssertFalse(StandardSigningEngine().supports([.deepVerification]))
    }
}
