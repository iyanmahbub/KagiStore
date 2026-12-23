//
//  HTTPRedirectRequestPolicyTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
@testable import KagiStoreKit

final class HTTPRedirectRequestPolicyTests: XCTestCase {
    private let policy = HTTPRedirectRequestPolicy()

    func testHTTPSRedirectCannotDowngradeToHTTP() {
        let request = URLRequest(url: URL(string: "http://feed.example.test/redirected")!)
        XCTAssertNil(
            policy.redirectedRequest(
                request,
                from: URL(string: "https://feed.example.test/source.json")))
    }

    func testHTTPSRedirectToAnotherHTTPSOriginStripsSensitiveHeaders() throws {
        var request = URLRequest(url: URL(string: "https://cdn.example.test/feed.json#private")!)
        request.setValue("Bearer secret", forHTTPHeaderField: "Authorization")
        request.setValue("Basic secret", forHTTPHeaderField: "Proxy-Authorization")
        request.setValue("session=secret", forHTTPHeaderField: "Cookie")
        request.setValue("https://feed.example.test/private", forHTTPHeaderField: "Referer")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let redirected = try XCTUnwrap(
            policy.redirectedRequest(
                request,
                from: URL(string: "https://feed.example.test/source.json")))

        XCTAssertNil(redirected.value(forHTTPHeaderField: "Authorization"))
        XCTAssertNil(redirected.value(forHTTPHeaderField: "Proxy-Authorization"))
        XCTAssertNil(redirected.value(forHTTPHeaderField: "Cookie"))
        XCTAssertNil(redirected.value(forHTTPHeaderField: "Referer"))
        XCTAssertEqual(redirected.value(forHTTPHeaderField: "Accept"), "application/json")
        XCTAssertNil(redirected.url?.fragment)
    }

    func testSameOriginRedirectRetainsAuthorizationAndNormalizesDefaultPort() throws {
        var request = URLRequest(url: URL(string: "https://feed.example.test:443/next")!)
        request.setValue("Bearer scoped", forHTTPHeaderField: "Authorization")

        let redirected = try XCTUnwrap(
            policy.redirectedRequest(
                request,
                from: URL(string: "https://feed.example.test/start")))

        XCTAssertEqual(redirected.value(forHTTPHeaderField: "Authorization"), "Bearer scoped")
    }

    func testPublicInternetPolicyRejectsLocalAndNumericAddressAliases() {
        let publicInternet = HTTPRedirectRequestPolicy(rejectPrivateNetworkDestinations: true)
        for raw in [
            "https://127.0.0.1/feed",
            "https://0x7f.0.0.1/feed",
            "https://router.local/feed",
            "https://metadata/feed",
        ] {
            XCTAssertNil(
                publicInternet.redirectedRequest(
                    URLRequest(url: URL(string: raw)!),
                    from: URL(string: "https://feed.example.test/source.json")), raw)
        }
        XCTAssertNotNil(
            publicInternet.redirectedRequest(
                URLRequest(url: URL(string: "https://cdn.example.test/feed.json")!),
                from: URL(string: "https://feed.example.test/source.json")))
    }

    func testRedirectRejectsUnsupportedSchemesAndUserInfo() {
        let file = URLRequest(url: URL(string: "file:///tmp/feed.json")!)
        XCTAssertNil(
            policy.redirectedRequest(
                file,
                from: URL(string: "https://feed.example.test/source.json")))

        let credentialURL = URLRequest(url: URL(string: "https://user:pass@cdn.example.test/feed")!)
        XCTAssertNil(
            policy.redirectedRequest(
                credentialURL,
                from: URL(string: "https://feed.example.test/source.json")))
    }
}
