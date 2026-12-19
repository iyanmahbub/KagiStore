import XCTest
@testable import KagiStoreKit

/// Revocation states are raw-value stable — dependents persist them.
final class CertificateValidationTests: XCTestCase {
    func testRevocationStateRawValuesAreStable() {
        XCTAssertEqual(RevocationStatus.State.valid.rawValue, "valid")
        XCTAssertEqual(RevocationStatus.State.revoked.rawValue, "revoked")
        XCTAssertNotEqual(RevocationStatus.State.valid,
                          RevocationStatus.State.revoked)
    }

    func testRevocationStatusIsEquatable() {
        XCTAssertEqual(RevocationStatus(state: .valid),
                       RevocationStatus(state: .valid))
    }
}
