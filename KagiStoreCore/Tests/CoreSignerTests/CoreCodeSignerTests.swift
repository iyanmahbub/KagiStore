// Copyright (c) KagiStore. All rights reserved.

import CoreSigner
import Foundation
import KagiFoundation
import XCTest

final class CoreCodeSignerTests: XCTestCase {
    func testReservedSignerReportsUnavailable() async {
        let signer = CoreCodeSigner()
        let configuration = CoreCodeSigner.Configuration(
            bundleIdentifier: "com.example.app",
            displayName: "Example",
            version: "1.0"
        )

        do {
            _ = try await signer.signIPA(
                at: URL(fileURLWithPath: "/tmp/example.ipa"),
                p12Data: Data(),
                p12Password: "",
                mobileProvisionData: Data(),
                configuration: configuration,
                outputDirectory: URL(fileURLWithPath: "/tmp")
            )
            XCTFail("The reserved signer should report that signing is unavailable.")
        } catch let error as KagiError {
            XCTAssertEqual(error, .unavailable("CoreCodeSigner is reserved for a future release."))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }
}
