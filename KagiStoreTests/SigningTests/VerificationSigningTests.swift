import XCTest
import KagiStoreKit

/// Verification capability routing: deep verification resolves only
/// to the backend that declares it.
final class VerificationSigningTests: XCTestCase {
    func testBaselineIsSatisfiedByEveryBackend() {
        for selection in SigningBackendSelection.allCases {
            XCTAssertTrue(selection.makeSigner().supports(.baseline),
                          "\(selection.rawValue) must satisfy the baseline")
        }
    }

    func testDeepVerificationIsExclusiveToNative() {
        let deep = SigningBackendSelection.allCases.filter {
            $0.makeSigner().supports(.deepVerification)
        }
        XCTAssertEqual(deep, [.native])
    }

    func testStructuralVerificationIsWidespreadButNotUniversalClaim() {
        // Structural post-sign checks are baseline; deep re-parsing is
        // not. The distinction keeps selection honest.
        XCTAssertTrue(CoreSigner().supports(.structuralVerification))
        XCTAssertFalse(CoreSigner().supports(.deepVerification))
    }
}
