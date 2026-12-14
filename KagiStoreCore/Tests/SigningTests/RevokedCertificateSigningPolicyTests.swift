// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import XCTest

final class RevokedCertificateSigningPolicyTests: XCTestCase {
    func testEachPolicyHandlesRevokedAndValidResponses() {
        let revoked = RevocationStatus.revoked(date: nil, reason: "keyCompromise")
        let valid = RevocationStatus.valid

        XCTAssertEqual(RevokedCertificateSigningPolicy.block.decision(for: revoked), .blocked)
        XCTAssertEqual(RevokedCertificateSigningPolicy.warn.decision(for: revoked), .confirmationRequired)
        XCTAssertEqual(
            RevokedCertificateSigningPolicy.warn.decision(for: revoked, confirmed: true),
            .proceed
        )
        XCTAssertEqual(RevokedCertificateSigningPolicy.allow.decision(for: revoked), .proceed)
        for policy in RevokedCertificateSigningPolicy.allCases {
            XCTAssertEqual(policy.decision(for: valid), .proceed)
        }
    }

    func testUnknownAndFailedResponsesRemainPolicyNeutral() {
        for status in [RevocationStatus.unknown, .checkFailed] {
            for policy in RevokedCertificateSigningPolicy.allCases {
                XCTAssertEqual(policy.decision(for: status), .proceed)
            }
        }
    }
}
