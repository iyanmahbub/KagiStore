// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import XCTest

final class RedirectHeaderPolicyTests: XCTestCase {
    func testCrossHostRedirectRemovesOriginBoundHeaders() throws {
        let source = try XCTUnwrap(URL(string: "https://source.example/app.ipa"))
        let destination = try XCTUnwrap(URL(string: "https://mirror.example/app.ipa"))
        var request = URLRequest(url: destination)
        request.setValue("https://source.example/", forHTTPHeaderField: "Referer")
        request.setValue("session=private", forHTTPHeaderField: "Cookie")
        request.setValue("Bearer secret", forHTTPHeaderField: "Authorization")
        let sanitized = RedirectHeaderPolicy.applying(to: request, from: source)
        XCTAssertNil(sanitized.value(forHTTPHeaderField: "Referer"))
        XCTAssertNil(sanitized.value(forHTTPHeaderField: "Cookie"))
        XCTAssertNil(sanitized.value(forHTTPHeaderField: "Authorization"))
    }

    func testSameHostRedirectKeepsRequestHeaders() throws {
        let source = try XCTUnwrap(URL(string: "https://source.example/old.ipa"))
        let destination = try XCTUnwrap(URL(string: "https://SOURCE.example/new.ipa"))
        var request = URLRequest(url: destination)
        request.setValue("session=value", forHTTPHeaderField: "Cookie")
        let sanitized = RedirectHeaderPolicy.applying(to: request, from: source)
        XCTAssertEqual(sanitized.value(forHTTPHeaderField: "Cookie"), "session=value")
    }
}
