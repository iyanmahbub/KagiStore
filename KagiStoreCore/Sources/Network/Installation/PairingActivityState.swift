// Copyright (c) KagiStore. All rights reserved.

import Foundation
#if canImport(ActivityKit) && os(iOS)
import ActivityKit
#endif

/// Lifecycle for a short-lived verification code shown while a pairing or sign-in check runs.
public enum PairingActivityStatus: String, Codable, CaseIterable, Hashable, Sendable {
    case waiting
    case verifying
    case verified
    case failed
    case cancelled

    public var isTerminal: Bool {
        switch self {
        case .verified, .failed, .cancelled: true
        case .waiting, .verifying: false
        }
    }
}

/// A validated six-digit code and its monotonic pairing-verification state.
public struct PairingActivityState: Codable, Equatable, Sendable {
    public enum TransitionError: Error, Equatable, Sendable {
        case invalidCode
        case invalidTransition(from: PairingActivityStatus, to: PairingActivityStatus)
    }

    public let verificationCode: String
    public private(set) var status: PairingActivityStatus

    public init(verificationCode: String, status: PairingActivityStatus = .waiting) throws {
        guard verificationCode.utf8.count == 6,
              verificationCode.utf8.allSatisfy({ (48...57).contains($0) }) else {
            throw TransitionError.invalidCode
        }
        self.verificationCode = verificationCode
        self.status = status
    }

    public mutating func transition(to next: PairingActivityStatus) throws {
        let allowed: Bool
        switch (status, next) {
        case (.waiting, .verifying), (.waiting, .cancelled),
             (.verifying, .verified), (.verifying, .failed), (.verifying, .cancelled):
            allowed = true
        default:
            allowed = false
        }
        guard allowed else { throw TransitionError.invalidTransition(from: status, to: next) }
        status = next
    }
}

#if canImport(ActivityKit) && os(iOS)
/// Shared ActivityKit contract used by the app and the widget extension.
public struct PairingVerificationActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable, Sendable {
        public let verificationCode: String
        public let status: PairingActivityStatus
        public let updatedAt: Date

        public init(verificationCode: String, status: PairingActivityStatus, updatedAt: Date = .now) {
            self.verificationCode = verificationCode
            self.status = status
            self.updatedAt = updatedAt
        }
    }

    public let sessionID: UUID
    public let title: String

    public init(sessionID: UUID = UUID(), title: String = "Pairing verification") {
        self.sessionID = sessionID
        self.title = title
    }
}
#endif
