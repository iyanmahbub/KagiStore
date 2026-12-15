// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import XCTest

final class CertificateHandoffManifestTests: XCTestCase {
    func testHTTPSManifestHandoffPreservesExactURLInInstallAction() throws {
        let manifestURL = try XCTUnwrap(URL(string: "https://files.example.test/private/handoff.json"))
        let session = try LocalInstallManifest.externalSession(for: manifestURL)
        let components = try XCTUnwrap(URLComponents(url: session.installationURL, resolvingAgainstBaseURL: false))

        XCTAssertEqual(components.scheme, "itms-services")
        XCTAssertEqual(components.queryItems?.first(where: { $0.name == "url" })?.value, manifestURL.absoluteString)
        XCTAssertNil(session.serverURL)
    }

    func testHandoffRejectsInsecureAndCredentialBearingManifestURLs() throws {
        let insecureURL = try XCTUnwrap(URL(string: "http://files.example.test/handoff.json"))
        let credentialURL = try XCTUnwrap(URL(string: "https://user:secret@files.example.test/handoff.json"))

        XCTAssertThrowsError(try LocalInstallManifest.externalSession(for: insecureURL))
        XCTAssertThrowsError(try LocalInstallManifest.externalSession(for: credentialURL))
    }
}
