// Copyright (c) KagiStore. All rights reserved.

import Foundation
import XCTest
@testable import Signing

final class AppleIDGrandSlamRequestTests: XCTestCase {
    func testXcodeTokenExchangeUsesGrandSlamServiceFromURLBag() throws {
        let endpoint = "https://gsa.apple.com/custom/grandslam/service"
        let url = try XCTUnwrap(GrandSlamAppTokenExchange.serviceURL(from: ["gsService": endpoint]))
        XCTAssertEqual(url.absoluteString, endpoint)
        XCTAssertNil(GrandSlamAppTokenExchange.serviceURL(from: [:]))
        XCTAssertNil(GrandSlamAppTokenExchange.serviceURL(from: ["gsService": "http://gsa.apple.com/service"]))
    }

    func testXcodeTokenPayloadUsesExpectedApplicationAndClientParameters() {
        let clientParameters: [String: Any] = ["bootstrap": true, "X-Apple-I-MD": "nonce"]
        let payload = GrandSlamAppTokenExchange.requestPayload(
            adsid: "account-id",
            idmsToken: "identity-token",
            sessionKey: Data(repeating: 1, count: 32),
            sessionCookie: Data("cookie".utf8),
            clientParameters: clientParameters
        )
        XCTAssertEqual(payload["app"] as? [String], ["com.apple.gs.xcode.auth"])
        XCTAssertEqual(payload["o"] as? String, "apptokens")
        XCTAssertEqual(payload["u"] as? String, "account-id")
        XCTAssertEqual(payload["t"] as? String, "identity-token")
        XCTAssertEqual(payload["c"] as? Data, Data("cookie".utf8))
        XCTAssertEqual((payload["cpd"] as? [String: Any])?["X-Apple-I-MD"] as? String, "nonce")
        XCTAssertNotNil(payload["checksum"] as? Data)
    }

    func testXcodeTokenExchangePreservesAnisetteAndSessionHeaders() {
        let anisette = AnisetteHeaderBundle(
            clientInfo: "exact-client-info",
            userAgent: "exact-user-agent",
            headers: ["X-Apple-I-MD": "one-time-password", "X-Apple-I-MD-LU": "local-user"]
        )
        let headers = GrandSlamAppTokenExchange.requestHeaders(
            anisette: anisette,
            sessionHeaders: ["X-Apple-ID-Session-Id": "session-id", "scnt": "csrf"]
        )
        XCTAssertEqual(headers["User-Agent"], "exact-user-agent")
        XCTAssertEqual(headers["X-MMe-Client-Info"], "exact-client-info")
        XCTAssertEqual(headers["X-Apple-I-MD"], "one-time-password")
        XCTAssertEqual(headers["X-Apple-ID-Session-Id"], "session-id")
        XCTAssertEqual(headers["scnt"], "csrf")
        XCTAssertEqual(headers["X-Apple-App-Info"], "com.apple.gs.xcode.auth")
    }
}
