// Copyright (c) KagiStore. All rights reserved.

import Storage
import XCTest
@testable import KagiStore

final class AppConfigurationTests: XCTestCase {
    func testResolvesBundleIdentityAndVersion() {
        let configuration = AppConfiguration(info: [
            "CFBundleIdentifier": "com.kagistore.app.dev",
            "CFBundleShortVersionString": "1.2.3",
            "SSLCertBaseURL": "https://certs.example.test",
            "AnisetteServerURL": "https://anisette.example.test"
        ])
        XCTAssertEqual(configuration.bundleIdentifier, "com.kagistore.app.dev")
        XCTAssertEqual(configuration.version, "1.2.3")
        XCTAssertEqual(configuration.sslCertificateBaseURL?.absoluteString, "https://certs.example.test")
        XCTAssertEqual(configuration.anisetteServerURL?.absoluteString, "https://anisette.example.test")
    }
}
