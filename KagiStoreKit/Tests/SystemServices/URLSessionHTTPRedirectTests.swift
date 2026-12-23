//
//  URLSessionHTTPRedirectTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
@testable import KagiStoreKit
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

final class URLSessionHTTPRedirectTests: XCTestCase {
    func testProductionDelegateRefusesAnHTTPSDowngrade() async throws {
        RedirectURLProtocolState.shared.reset()
        defer { RedirectURLProtocolState.shared.reset() }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RedirectURLProtocol.self]
        let client = URLSessionHTTPClient(configuration: configuration)
        let request = URLRequest(url: URL(string: "https://feed.example.test/downgrade")!)

        let (_, response) = try await client.data(for: request)

        XCTAssertEqual(response.statusCode, 302)
        XCTAssertEqual(RedirectURLProtocolState.shared.authorizationHeaders.count, 1)
    }

    func testCrossOriginRedirectUsesTheProductionDelegateAndDropsAuthorization() async throws {
        RedirectURLProtocolState.shared.reset()
        defer { RedirectURLProtocolState.shared.reset() }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RedirectURLProtocol.self]
        configuration.httpShouldSetCookies = false
        let client = URLSessionHTTPClient(configuration: configuration)
        var request = URLRequest(url: URL(string: "https://feed.example.test/start")!)
        request.setValue("Bearer test-token", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (body, response) = try await client.data(for: request)

        XCTAssertEqual(response.statusCode, 200)
        XCTAssertEqual(body, Data("accepted".utf8))
        let recorded = RedirectURLProtocolState.shared.authorizationHeaders
        XCTAssertEqual(recorded.count, 2)
        XCTAssertEqual(recorded[0], "Bearer test-token")
        XCTAssertNil(recorded[1])
    }
}

private final class RedirectURLProtocolState: @unchecked Sendable {
    static let shared = RedirectURLProtocolState()

    private let lock = NSLock()
    private var receivedAuthorizationHeaders: [String?] = []

    var authorizationHeaders: [String?] {
        lock.lock()
        defer { lock.unlock() }
        return receivedAuthorizationHeaders
    }

    func reset() {
        lock.lock()
        defer { lock.unlock() }
        receivedAuthorizationHeaders = []
    }

    func record(_ request: URLRequest) {
        lock.lock()
        defer { lock.unlock() }
        receivedAuthorizationHeaders.append(request.value(forHTTPHeaderField: "Authorization"))
    }
}

private final class RedirectURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool {
        ["feed.example.test", "cdn.example.test", "insecure.example.test"].contains(request.url?.host ?? "")
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }

        RedirectURLProtocolState.shared.record(request)
        let statusCode: Int
        let headers: [String: String]
        let body: Data
        if url.host == "feed.example.test" {
            statusCode = 302
            let location =
                url.path == "/downgrade"
                ? "http://insecure.example.test/final"
                : "https://cdn.example.test/final"
            headers = ["Location": location]
            body = Data()
        } else {
            statusCode = 200
            headers = ["Content-Type": "application/octet-stream"]
            body = Data("accepted".utf8)
        }

        guard
            let response = HTTPURLResponse(
                url: url,
                statusCode: statusCode,
                httpVersion: "HTTP/1.1",
                headerFields: headers)
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        if statusCode == 302, let location = headers["Location"],
            let destinationURL = URL(string: location, relativeTo: url)?.absoluteURL
        {
            var redirectedRequest = request
            redirectedRequest.url = destinationURL
            client?.urlProtocol(
                self,
                wasRedirectedTo: redirectedRequest,
                redirectResponse: response)
            return
        }

        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !body.isEmpty { client?.urlProtocol(self, didLoad: body) }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
