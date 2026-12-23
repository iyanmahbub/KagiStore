//
//  NovaDNSDynamicClientTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif
import XCTest
@testable import KagiStoreKit

final class NovaDNSDynamicClientTests: XCTestCase {
    private final class MockHTTP: HTTPClient, @unchecked Sendable {
        let status: Int
        private let lock = NSLock()
        private var storedRequest: URLRequest?

        init(status: Int) { self.status = status }

        var request: URLRequest? {
            lock.lock(); defer { lock.unlock() }
            return storedRequest
        }

        private func record(_ request: URLRequest) {
            lock.lock(); storedRequest = request; lock.unlock()
        }

        func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            record(request)
            let response = HTTPURLResponse(
                url: request.url!, statusCode: status,
                httpVersion: "HTTP/1.1", headerFields: nil)!
            return (Data(), response)
        }

        func metadata(for request: URLRequest) async throws -> HTTPURLResponse {
            throw URLError(.unsupportedURL)
        }

        func bytes(
            for request: URLRequest, limit: Int64?,
            onChunk: @escaping @Sendable (Data, Int64, Int64?) -> Void
        ) async throws -> HTTPURLResponse {
            throw URLError(.unsupportedURL)
        }
    }

    func testSendsFixedHTTPSPostAndAcceptsSuccessfulResponse() async throws {
        let http = MockHTTP(status: 204)
        let status = try await NovaDNSDynamicClient(http: http).enablePPQ()

        XCTAssertEqual(status, 204)
        XCTAssertEqual(http.request?.httpMethod, "POST")
        XCTAssertEqual(http.request?.url?.scheme, "https")
        XCTAssertEqual(http.request?.url?.host, "api.novadev.vip")
        XCTAssertEqual(http.request?.url?.path, "/api/novadns-dynamic/enablePPQ")
    }

    func testNonSuccessStatusIsSurfacedForSafeFallback() async {
        do {
            _ = try await NovaDNSDynamicClient(http: MockHTTP(status: 503)).enablePPQ()
            XCTFail("non-success status must not be reported as activation")
        } catch let error as NovaDNSDynamicClient.ClientError {
            XCTAssertEqual(error, .httpStatus(503))
        } catch {
            XCTFail("unexpected error: \(error)")
        }
    }
}
