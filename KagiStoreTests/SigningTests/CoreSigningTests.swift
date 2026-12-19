import XCTest
import KagiStoreKit

/// Core backend contract: identity, capabilities, and the selection
/// behavior that routes requests to it.
final class CoreSigningTests: XCTestCase {
    func testIdentity() {
        let signer = CoreSigner()
        XCTAssertEqual(signer.id, .core)
        XCTAssertEqual(signer.displayName, "Core")
    }

    func testDeclaresBaselineButNotDeepVerification() {
        let signer = CoreSigner()
        XCTAssertTrue(signer.supports(.baseline))
        XCTAssertTrue(signer.supports(.tweakInjection))
        XCTAssertFalse(signer.supports(.deepVerification),
                       "deep re-parsing belongs to the Native backend")
    }

    func testAutomaticWalkPrefersCoreForInjection() throws {
        let picked = try SignerSelector()
            .select(required: [.tweakInjection], configuration: .init())
        XCTAssertEqual(picked.id, .core)
    }
}
