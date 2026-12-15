// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation

/// Stable, non-secret identity for one saved team operation.
public struct AppleIDTeamWorkItem: Sendable, Equatable, Identifiable {
    public let accountID: UUID
    public let teamIdentifier: String
    public var id: UUID { accountID }

    public init(accountID: UUID, teamIdentifier: String) {
        self.accountID = accountID
        self.teamIdentifier = teamIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    }
}

public enum AppleIDTeamFailureCategory: String, Sendable, Equatable {
    case authentication
    case verificationRequired
    case quota
    case serviceUnavailable
    case rateLimited
    case other
}

/// Redacted, team-scoped outcome. Credential payloads and raw request bodies are never retained.
public struct AppleIDTeamBatchFailure: Sendable, Equatable {
    public let teamIdentifier: String
    public let category: AppleIDTeamFailureCategory
    public let summary: String

    public init(teamIdentifier: String, category: AppleIDTeamFailureCategory, summary: String) {
        self.teamIdentifier = teamIdentifier
        self.category = category
        self.summary = summary
    }
}

public enum AppleIDTeamBatchOutcome<Value: Sendable>: Sendable {
    case succeeded(teamIdentifier: String, value: Value)
    case failed(AppleIDTeamBatchFailure)
    case cancelled(teamIdentifier: String)
}

/// Runs account-scoped work serially and isolates each team's failure so later healthy teams run.
public enum AppleIDTeamBatchCoordinator {
    public static func perform<Team: Sendable, Value: Sendable>(
        teams: [Team],
        teamIdentifier: @Sendable (Team) -> String,
        operation: @MainActor @Sendable (Team) async throws -> Value
    ) async -> [AppleIDTeamBatchOutcome<Value>] {
        var outcomes: [AppleIDTeamBatchOutcome<Value>] = []
        for team in teams {
            let identifier = teamIdentifier(team).trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            guard !Task.isCancelled else {
                outcomes.append(.cancelled(teamIdentifier: identifier))
                break
            }
            do {
                let value = try await operation(team)
                outcomes.append(.succeeded(teamIdentifier: identifier, value: value))
            } catch is CancellationError {
                outcomes.append(.cancelled(teamIdentifier: identifier))
                break
            } catch {
                outcomes.append(.failed(failure(for: error, teamIdentifier: identifier)))
            }
        }
        return outcomes
    }

    public static func failure(for error: any Error, teamIdentifier: String) -> AppleIDTeamBatchFailure {
        let normalizedTeam = teamIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let category: AppleIDTeamFailureCategory
        if let authentication = error as? AppleIDAuthenticationError {
            if authentication.httpStatusCode == 503 {
                category = .serviceUnavailable
            } else if authentication.httpStatusCode == 429 || authentication.kind == .rateLimited {
                category = .rateLimited
            } else {
                switch authentication.kind {
                case .twoFactorRequired, .invalidVerificationCode:
                    category = .verificationRequired
                case .invalidCredentials, .accountLocked:
                    category = .authentication
                case .rateLimited:
                    category = .rateLimited
                case .anisetteRejected, .serverRejected:
                    category = .other
                }
            }
        } else if error is AppleIDAppIDUsageLedger.UsageError {
            category = .quota
        } else if let status = (error as? any HTTPStatusCodeProviding)?.httpStatusCode {
            if status == 503 { category = .serviceUnavailable }
            else if status == 429 { category = .rateLimited }
            else { category = .other }
        } else {
            category = .other
        }
        let summary: String
        switch category {
        case .authentication: summary = "Authentication failed for this team."
        case .verificationRequired: summary = "This team requires a fresh two-factor verification."
        case .quota: summary = "This team has reached its App ID quota."
        case .serviceUnavailable: summary = "Apple services are temporarily unavailable for this team."
        case .rateLimited: summary = "Requests for this team are being rate limited."
        case .other: summary = "The operation failed for this team."
        }
        return AppleIDTeamBatchFailure(
            teamIdentifier: normalizedTeam,
            category: category,
            summary: summary
        )
    }
}
