//
//  OCSPRevocationStatusTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit
#if canImport(CryptoKit)
    import CryptoKit
#endif

final class OCSPRevocationStatusTests: XCTestCase {
    #if canImport(CryptoKit)
        func testFreshVerifiedGoodStatusMustBindToExactCertificate() {
            let now = Date(timeIntervalSince1970: 1_800_000_000)
            let certificate = Data("certificate DER fixture".utf8)
            let fingerprint = Data(SHA256.hash(data: certificate))
            let status = RevocationStatus(
                state: .valid,
                checkedAt: now,
                producedAt: now,
                certificateFingerprint: fingerprint,
                signatureVerified: true)

            XCTAssertTrue(status.isFreshVerifiedGood(for: certificate, now: now))
            XCTAssertFalse(
                status.isFreshVerifiedGood(
                    for: Data("different certificate".utf8), now: now))
        }

        func testStaleOrFutureEvidenceIsRejected() {
            let now = Date(timeIntervalSince1970: 1_800_000_000)
            let certificate = Data("certificate DER fixture".utf8)
            let fingerprint = Data(SHA256.hash(data: certificate))
            let stale = RevocationStatus(
                state: .valid,
                checkedAt: now.addingTimeInterval(-16 * 60),
                producedAt: now,
                certificateFingerprint: fingerprint,
                signatureVerified: true)
            let future = RevocationStatus(
                state: .valid,
                checkedAt: now,
                producedAt: now.addingTimeInterval(6 * 60),
                certificateFingerprint: fingerprint,
                signatureVerified: true)

            XCTAssertFalse(stale.isFreshVerifiedGood(for: certificate, now: now))
            XCTAssertFalse(future.isFreshVerifiedGood(for: certificate, now: now))
        }
    #endif

    func testPublicDisplayStatusCannotAuthorizeSigning() {
        let status = RevocationStatus(state: .valid)
        XCTAssertFalse(
            status.isFreshVerifiedGood(
                for: Data("certificate DER fixture".utf8)))
    }
}
