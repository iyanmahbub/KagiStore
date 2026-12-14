// Copyright (c) KagiStore. All rights reserved.

import Foundation
import XCTest
@testable import Signing

final class AppleIDDeveloperCertificateRecoveryTests: XCTestCase {
    func test7460ListsRevokesAndRetriesCSRSubmission() async throws {
        let recorder = CertificateRecoveryRecorder()
        let operations = AppleIDDeveloperCertificateRecovery.Operations(
            listCertificates: { await recorder.listCertificates() },
            revokeCertificate: { serial in await recorder.revoke(serial) },
            submitCSR: { try await recorder.submitCSR() },
            willReplaceCertificate: nil
        )

        let result = try await AppleIDDeveloperCertificateRecovery.obtainCertificate(
            locallyHeldSerialNumbers: [],
            automaticallyReplace: true,
            operations: operations
        )

        XCTAssertEqual(result, Data("new-certificate".utf8))
        let events = await recorder.events()
        XCTAssertEqual(events, ["submit-1", "list", "revoke-A1B2C3", "submit-2"])
    }

    func testCertificateWithLocallyHeldKeyIsNotRevoked() async throws {
        let recorder = CertificateRecoveryRecorder()
        let operations = AppleIDDeveloperCertificateRecovery.Operations(
            listCertificates: { await recorder.listCertificates() },
            revokeCertificate: { serial in await recorder.revoke(serial) },
            submitCSR: { try await recorder.submitCSR() },
            willReplaceCertificate: nil
        )

        do {
            _ = try await AppleIDDeveloperCertificateRecovery.obtainCertificate(
                locallyHeldSerialNumbers: ["a1b2c3"],
                automaticallyReplace: true,
                operations: operations
            )
            XCTFail("An already-held certificate should leave the portal error unrecovered.")
        } catch AppleIDDeveloperPortalError.certificateLimitReached {
            let events = await recorder.events()
            XCTAssertEqual(events, ["submit-1", "list"])
        }
    }

    func testAutomaticReplacementCanBeDisabled() async throws {
        let recorder = CertificateRecoveryRecorder()
        let operations = AppleIDDeveloperCertificateRecovery.Operations(
            listCertificates: { await recorder.listCertificates() },
            revokeCertificate: { serial in await recorder.revoke(serial) },
            submitCSR: { try await recorder.submitCSR() },
            willReplaceCertificate: nil
        )

        do {
            _ = try await AppleIDDeveloperCertificateRecovery.obtainCertificate(
                locallyHeldSerialNumbers: [],
                automaticallyReplace: false,
                operations: operations
            )
            XCTFail("Disabled replacement should preserve Apple's portal error.")
        } catch AppleIDDeveloperPortalError.certificateLimitReached {
            let events = await recorder.events()
            XCTAssertEqual(events, ["submit-1"])
        }
    }

    func testDeveloperPortalLimitsMapToDistinctErrors() {
        XCTAssertEqual(AppleIDDeveloperPortalError.from(resultCode: 7460), .certificateLimitReached)
        XCTAssertEqual(AppleIDDeveloperPortalError.from(resultCode: 37), .appIDLimitReached)
        XCTAssertNil(AppleIDDeveloperPortalError.from(resultCode: 7461))
    }
}

private actor CertificateRecoveryRecorder {
    private var calls: [String] = []
    private var attempts = 0

    func listCertificates() -> [AppleIDPortalDevelopmentCertificate] {
        calls.append("list")
        return [AppleIDPortalDevelopmentCertificate(serialNumber: "A1B2C3")]
    }

    func revoke(_ serialNumber: String) {
        calls.append("revoke-\(serialNumber)")
    }

    func submitCSR() throws -> Data {
        attempts += 1
        calls.append("submit-\(attempts)")
        if attempts == 1 { throw AppleIDDeveloperPortalError.certificateLimitReached }
        return Data("new-certificate".utf8)
    }

    func events() -> [String] { calls }
}
