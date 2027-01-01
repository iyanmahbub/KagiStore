//
//  AppleIDGrandSlamSRPExchangeTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
@testable import KagiStoreKit

final class AppleIDGrandSlamSRPExchangeTests: XCTestCase {
    func testClientPerformsInitAndCompleteFramesAndReturnsTwoFactorState() async throws {
        let initResponse = try plist([
            "Response": [
                "s": Data([0x01, 0x02, 0x03, 0x04]),
                "B": Data([0x02]),
                "i": 16,
                "c": "challenge-cookie",
                "sp": "s2k",
            ]
        ])
        let completeResponse = try plist([
            "Response": [
                "Status": ["ec": -20101, "au": "trustedDeviceSecondaryAuth"]
            ]
        ])
        let fixture = SRPHTTPFixture(responses: [
            (
                initResponse,
                http(
                    200,
                    headers: [
                        "X-Apple-ID-Session-Id": "sid-1",
                        "scnt": "csrf-1",
                        "Set-Cookie": "session=one; Path=/",
                    ])
            ),
            (
                completeResponse,
                http(
                    200,
                    headers: [
                        "Set-Cookie": "flow=two; Path=/"
                    ])
            ),
        ])
        let client = AppleIDGrandSlamSRPExchange(transport: { request in
            try await fixture.respond(to: request)
        })
        let anisette = AnisetteHeaderBundle(
            clientInfo: "client-info",
            userAgent: "test-agent",
            headers: ["X-Apple-I-MD": "machine-otp"])
        let request = GrandSlamSRPRequest(
            email: "User@Example.Test",
            password: "do-not-send-this-password",
            serviceURL: try XCTUnwrap(URL(string: "https://gsa.apple.com/grandslam/GsService2/gsService")),
            anisette: anisette)

        let exchange = try await client.perform(request)
        let requests = await fixture.requests
        XCTAssertEqual(requests.count, 2)
        XCTAssertTrue(exchange.requiresTwoFactor)
        XCTAssertEqual(exchange.authStatus, "trustedDeviceSecondaryAuth")
        XCTAssertEqual(exchange.srpSessionKey.count, 32)
        XCTAssertEqual(exchange.clientPublicKey.count, 256)
        XCTAssertEqual(exchange.clientProof.count, 32)
        XCTAssertEqual(exchange.sessionHeaders["scnt"], "csrf-1")
        XCTAssertEqual(exchange.sessionHeaders["X-Apple-ID-Session-Id"], "sid-1")
        XCTAssertEqual(exchange.sessionHeaders["Cookie"], "flow=two; session=one")

        let initBody = try XCTUnwrap(requests[0].httpBody)
        let initPlist = try XCTUnwrap(
            try PropertyListSerialization.propertyList(
                from: initBody, options: [], format: nil) as? [String: Any])
        let initRequest = try XCTUnwrap(initPlist["Request"] as? [String: Any])
        XCTAssertEqual(initRequest["o"] as? String, "init")
        XCTAssertEqual(initRequest["u"] as? String, "user@example.test")
        XCTAssertEqual(initRequest["A2k"] as? Data, exchange.clientPublicKey)
        XCTAssertNil(initRequest["password"])
        XCTAssertFalse(String(decoding: initBody, as: UTF8.self).contains(request.password))

        let completeBody = try XCTUnwrap(requests[1].httpBody)
        let completePlist = try XCTUnwrap(
            try PropertyListSerialization.propertyList(
                from: completeBody, options: [], format: nil) as? [String: Any])
        let completeRequest = try XCTUnwrap(completePlist["Request"] as? [String: Any])
        XCTAssertEqual(completeRequest["o"] as? String, "complete")
        XCTAssertEqual(completeRequest["u"] as? String, "user@example.test")
        XCTAssertEqual(completeRequest["M1"] as? Data, exchange.clientProof)
        XCTAssertEqual(completeRequest["c"] as? String, "challenge-cookie")
        XCTAssertNil(completeRequest["password"])
        // The complete response has not arrived when this request is sent;
        // only the init response's cookie is available at this point. The
        // exchange result above verifies the subsequently merged flow cookie.
        XCTAssertEqual(requests[1].value(forHTTPHeaderField: "Cookie"), "session=one")
        XCTAssertEqual(requests[0].value(forHTTPHeaderField: "X-Apple-I-MD"), "machine-otp")
    }

    func testNonAppleOrInsecureServiceEndpointIsRejectedBeforeTransport() async throws {
        let fixture = SRPHTTPFixture(responses: [])
        let client = AppleIDGrandSlamSRPExchange(transport: { request in
            try await fixture.respond(to: request)
        })
        let request = GrandSlamSRPRequest(
            email: "user@example.test",
            password: "password",
            serviceURL: try XCTUnwrap(URL(string: "http://gsa.apple.com/grandslam")),
            anisette: AnisetteHeaderBundle(clientInfo: "info", userAgent: "ua", headers: [:]))
        do {
            _ = try await client.perform(request)
            XCTFail("Expected endpoint rejection")
        } catch let error as AppleIDServiceError {
            XCTAssertEqual(error, .invalidInput("Apple GrandSlam endpoint must be an Apple HTTPS URL."))
        }
        let capturedRequests = await fixture.requests
        XCTAssertEqual(capturedRequests.count, 0)
    }

    private func plist(_ object: [String: Any]) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: object, format: .xml, options: 0)
    }

    private func http(_ status: Int, headers: [String: String] = [:]) -> HTTPURLResponse {
        HTTPURLResponse(
            url: URL(string: "https://gsa.apple.com/grandslam/GsService2/gsService")!,
            statusCode: status,
            httpVersion: "HTTP/1.1",
            headerFields: headers)!
    }
}

private actor SRPHTTPFixture {
    private var responses: [(Data, HTTPURLResponse)]
    private(set) var requests: [URLRequest] = []

    init(responses: [(Data, HTTPURLResponse)]) {
        self.responses = responses
    }

    func respond(to request: URLRequest) throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        guard !responses.isEmpty else { throw URLError(.badServerResponse) }
        return responses.removeFirst()
    }
}
