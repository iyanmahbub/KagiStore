// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Storage
import XCTest
@testable import KagiStoreDomain

final class DomainModelTests: XCTestCase {
    func testErrorIncludesRecovery() {
        let error = KagiError.invalidInput("Invalid archive")
        XCTAssertEqual(error.errorDescription, "Invalid archive")
        XCTAssertNotNil(error.recoverySuggestion)
    }

    func testModelRoundTrip() throws {
        let app = AppPackage(name: "Example", bundleIdentifier: "example.app", version: "1")
        let data = try JSONEncoder().encode(app)
        XCTAssertEqual(try JSONDecoder().decode(AppPackage.self, from: data), app)
    }

    func testCertificateHealthSummaryReportsRemainingValidity() throws {
        let reference = Date(timeIntervalSince1970: 1_800_000_000)
        let summary = CertificateHealthSummary(
            certificateName: "Developer",
            expirationDate: reference.addingTimeInterval(2.5 * 86_400),
            revocationStatus: .valid,
            updatedAt: reference
        )

        XCTAssertEqual(summary.daysRemaining(referenceDate: reference), 3)
        XCTAssertEqual(summary.daysRemaining(referenceDate: reference.addingTimeInterval(3 * 86_400)), 0)
        let data = try JSONEncoder().encode(summary)
        XCTAssertEqual(try JSONDecoder().decode(CertificateHealthSummary.self, from: data), summary)
    }
}
