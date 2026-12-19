import XCTest
import KagiStoreKit

/// Native backend contract: the only signer that declares deep
/// verification, reached when a request demands it.
final class NativeSigningTests: XCTestCase {
    func testIdentity() {
        let signer = NativeSigner()
        XCTAssertEqual(signer.id, .native)
        XCTAssertEqual(signer.displayName, "Native")
    }

    func testDeclaresEveryCapabilityIncludingDeepVerification() {
        let signer = NativeSigner()
        XCTAssertTrue(signer.supports(.baseline))
        XCTAssertTrue(signer.supports(.tweakInjection))
        XCTAssertTrue(signer.supports(.deepVerification))
    }

    func testDeepVerificationRequestResolvesToNative() throws {
        let picked = try SignerSelector()
            .select(required: [.deepVerification], configuration: .init())
        XCTAssertEqual(picked.id, .native)
    }
}
