// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import Signing
import XCTest

final class AppleIDTeamBatchCoordinatorTests: XCTestCase {
    func testFailuresAreScopedAndHealthyTeamsContinue() async throws {
        let teams = [
            AppleIDTeamWorkItem(accountID: UUID(), teamIdentifier: "bad-auth"),
            AppleIDTeamWorkItem(accountID: UUID(), teamIdentifier: "bad-2fa"),
            AppleIDTeamWorkItem(accountID: UUID(), teamIdentifier: "bad-quota"),
            AppleIDTeamWorkItem(accountID: UUID(), teamIdentifier: "bad-503"),
            AppleIDTeamWorkItem(accountID: UUID(), teamIdentifier: "healthy")
        ]
        let outcomes = await AppleIDTeamBatchCoordinator.perform(
            teams: teams,
            teamIdentifier: \.teamIdentifier
        ) { team in
            switch team.teamIdentifier.lowercased() {
            case "bad-auth": throw AppleIDAuthenticationError(httpStatusCode: 401, grandSlamCode: "-22406", reason: nil)
            case "bad-2fa": throw AppleIDAuthenticationError(httpStatusCode: 401, grandSlamCode: "-20101", reason: nil)
            case "bad-quota": throw AppleIDAppIDUsageLedger.UsageError.weeklyLimitReached(nextAvailableDate: nil)
            case "bad-503": throw BatchHTTPError(httpStatusCode: 503)
            default: return team.teamIdentifier
            }
        }

        XCTAssertEqual(outcomes.count, 5)
        let failures = outcomes.compactMap { outcome -> AppleIDTeamBatchFailure? in
            guard case .failed(let failure) = outcome else { return nil }
            return failure
        }
        XCTAssertEqual(failures.map(\.teamIdentifier), ["BAD-AUTH", "BAD-2FA", "BAD-QUOTA", "BAD-503"])
        XCTAssertEqual(failures.map(\.category), [.authentication, .verificationRequired, .quota, .serviceUnavailable])
        XCTAssertTrue(failures.allSatisfy { !$0.summary.localizedCaseInsensitiveContains("token") })
        guard case .succeeded(let teamID, let result) = try XCTUnwrap(outcomes.last) else {
            return XCTFail("The healthy team should still be processed")
        }
        XCTAssertEqual(teamID, "HEALTHY")
        XCTAssertEqual(result, "HEALTHY")
    }

    private struct BatchHTTPError: HTTPStatusCodeProviding {
        let httpStatusCode: Int?
    }
}
