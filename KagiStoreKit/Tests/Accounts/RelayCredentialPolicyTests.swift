//
//  RelayCredentialPolicyTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
@testable import KagiStoreKit

private actor RequestCounter {
    private(set) var count = 0
    func record() { count += 1 }
}

private struct UnexpectedRequest: Error {}

private struct CountingHTTPClient: HTTPClient {
    let counter: RequestCounter

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        await counter.record()
        throw UnexpectedRequest()
    }

    func metadata(for request: URLRequest) async throws -> HTTPURLResponse {
        await counter.record()
        throw UnexpectedRequest()
    }

    func bytes(
        for request: URLRequest, limit: Int64?,
        onChunk: @escaping @Sendable (Data, Int64, Int64?) -> Void
    ) async throws -> HTTPURLResponse {
        await counter.record()
        throw UnexpectedRequest()
    }
}

final class RelayCredentialPolicyTests: XCTestCase {
    func testRelayCredentialsAndSessionTokensAreNotSentByDefault() async throws {
        let counter = RequestCounter()
        let authorizer = RelayAccountAuthorizer(
            relayURL: URL(string: "https://relay.example.invalid"),
            anisette: UnconfiguredAnisetteProvider(),
            http: CountingHTTPClient(counter: counter))
        let session = AccountSession(
            appleIDEmail: "user@example.invalid",
            teams: [],
            sessionToken: "should-not-be-sent",
            expiresAt: Date().addingTimeInterval(600))

        do {
            _ = try await authorizer.authorize(
                email: "user@example.invalid",
                password: "not-a-real-password",
                verificationCode: "123456")
            XCTFail("Default relay policy must reject credential transmission")
        } catch let error as AccountError {
            XCTAssertEqual(error, .credentialRelayDisabled)
        }

        do {
            _ = try await authorizer.refresh(session)
            XCTFail("Default relay policy must reject session-token transmission")
        } catch let error as AccountError {
            XCTAssertEqual(error, .credentialRelayDisabled)
        }

        do {
            try await authorizer.signOut(session)
            XCTFail("Default relay policy must reject session-token transmission")
        } catch let error as AccountError {
            XCTAssertEqual(error, .credentialRelayDisabled)
        }

        let requestCount = await counter.count
        XCTAssertEqual(requestCount, 0, "No HTTP request should be made")
    }
}
