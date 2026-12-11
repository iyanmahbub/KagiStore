// Copyright (c) KagiStore. All rights reserved.

import Foundation
import XCTest
@testable import Signing

final class AppleIDSRPAndSessionTests: XCTestCase {
    func testSRPVerifierExponentMatchesAppleCoreCryptoDerivation() {
        let salt = Data((0..<16).map { UInt8($0) })
        let passwordKey = Data((32..<64).map { UInt8($0) })

        let exponent = AppleIDSigningService.srpVerifierExponent(salt: salt, passwordKey: passwordKey)

        XCTAssertEqual(
            exponent.map { String(format: "%02x", $0) }.joined(),
            "405b72f6758a2ef38c6fb27e18f7b68098e0cea3f5b9faf14edcf845e38deeac"
        )
    }

    func testGrandSlamChallengeCapturesSessionHeadersCaseInsensitively() throws {
        let url = try XCTUnwrap(URL(string: "https://gsa.apple.com"))
        let response = try XCTUnwrap(HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: [
                "x-apple-id-session-id": "session-123",
                "scnt": "csrf-456",
                "Set-Cookie": "session=abc; Path=/; Secure",
                "Content-Type": "text/xml"
            ]
        ))

        let headers = AppleGrandSlamResponse.sessionHeaders(from: response)

        XCTAssertEqual(headers["X-Apple-ID-Session-Id"], "session-123")
        XCTAssertEqual(headers["scnt"], "csrf-456")
        XCTAssertEqual(headers["Cookie"], "session=abc")
        XCTAssertNil(headers["Content-Type"])
    }
}
