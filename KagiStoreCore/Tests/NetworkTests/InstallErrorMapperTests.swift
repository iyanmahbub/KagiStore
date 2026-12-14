// Copyright (c) KagiStore. All rights reserved.

import KagiStoreNetwork
import XCTest

final class InstallErrorMapperTests: XCTestCase {
    func testMapsEveryRequestedInstallFailureAndPreservesRawCode() {
        let cases: [(String, InstallErrorPresentation.Category)] = [
            ("lockdown: pairing not trusted", .lockdown),
            ("RPPairing session rejected", .remotePairing),
            ("AFC upload failed", .afc),
            ("misagent could not install profile", .misagent),
            ("HTTP 403 forbidden", .http403),
            ("HTTP 503 service unavailable", .http503),
            ("UDP bind failed on 127.0.0.1:51820", .loopbackPortConflict),
            ("missing provisioning profile entitlement", .profileOrEntitlement)
        ]

        for (rawCode, expectedCategory) in cases {
            let mapped = InstallErrorMapper.map(rawCode: rawCode)
            XCTAssertEqual(mapped.category, expectedCategory, rawCode)
            XCTAssertEqual(mapped.rawCode, rawCode)
            XCTAssertFalse(mapped.title.isEmpty)
            XCTAssertFalse(mapped.reason.isEmpty)
            XCTAssertFalse(mapped.nextStep.isEmpty)
        }
    }

    func testMapsUnknownFailureWithoutDroppingRawCode() {
        let value = "SomeTransport:71:opaque failure"
        let mapped = InstallErrorMapper.map(rawCode: value)
        XCTAssertEqual(mapped.category, .other)
        XCTAssertEqual(mapped.rawCode, value)
    }
}
