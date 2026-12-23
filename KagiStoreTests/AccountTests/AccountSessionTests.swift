//
//  AccountSessionTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// Account session value types: teams round-trip and error identity.
final class AccountSessionTests: XCTestCase {
    func testTeamCodableRoundTrip() throws {
        let team = AccountSession.Team(
            identifier: "TEAM1",
            name: "Dev Team",
            appIDLimit: 10, appIDUsed: 2)
        let data = try JSONEncoder().encode(team)
        let decoded = try JSONDecoder().decode(
            AccountSession.Team.self,
            from: data)
        XCTAssertEqual(decoded, team)
        XCTAssertEqual(decoded.appIDUsed, 2)
    }

    func testAccountErrorIdentity() {
        XCTAssertEqual(AccountError.sessionExpired, .sessionExpired)
        XCTAssertEqual(
            AccountError.relayFailed("x"),
            .relayFailed("x"))
        XCTAssertNotEqual(
            AccountError.invalidCredentials,
            AccountError.notConfigured)
        XCTAssertEqual(
            AccountError.credentialRelayDisabled,
            .credentialRelayDisabled)
    }
}
