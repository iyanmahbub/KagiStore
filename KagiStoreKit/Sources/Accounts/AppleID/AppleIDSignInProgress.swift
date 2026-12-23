//
//  AppleIDSignInProgress.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import Foundation

/// Ordered stages presented while a free Apple ID developer identity is prepared.
public enum AppleIDSignInStage: Int, CaseIterable, Equatable, Identifiable, Sendable {
    case deviceIdentityVerification
    case appleIDAuthentication
    case twoFactorSecurityCheck
    case developerSessionAuthorization
    case deviceUDIDRegistration
    case signingCertificateSetup

    public var id: Int { rawValue }

    public var title: String {
        switch self {
        case .deviceIdentityVerification: "Device Identity Verification"
        case .appleIDAuthentication: "Apple ID Authentication"
        case .twoFactorSecurityCheck: "Two-Factor Security Check"
        case .developerSessionAuthorization: "Developer Session Authorization"
        case .deviceUDIDRegistration: "Device UDID Registration"
        case .signingCertificateSetup: "Signing Certificate Setup"
        }
    }

    public var subtitle: String {
        switch self {
        case .deviceIdentityVerification: "Preparing secure device credentials…"
        case .appleIDAuthentication: "Verifying account credentials…"
        case .twoFactorSecurityCheck: "Confirming trusted session…"
        case .developerSessionAuthorization: "Establishing developer access…"
        case .deviceUDIDRegistration: "Registering this device with your team…"
        case .signingCertificateSetup: "Generating development certificate & identity…"
        }
    }
}

public enum AppleIDSignInStageStatus: Equatable, Sendable {
    case pending
    case active
    case completed
    case failed
}

public enum AppleIDSignInProgressEvent: Sendable {
    case reset
    case started(AppleIDSignInStage)
    case completed(AppleIDSignInStage)
    case replacingDevelopmentCertificate
    case developmentCertificateReplaced
}

public typealias AppleIDSignInProgressHandler = @MainActor @Sendable (AppleIDSignInProgressEvent) -> Void

/// Small deterministic state machine shared by the login view and its regression tests.
public struct AppleIDSignInProgress: Equatable, Sendable {
    public private(set) var statuses: [AppleIDSignInStageStatus] =
        Array(repeating: .pending, count: AppleIDSignInStage.allCases.count)
    public private(set) var failureMessages: [String?] =
        Array(repeating: nil, count: AppleIDSignInStage.allCases.count)

    public init() {}

    public var activeStage: AppleIDSignInStage? {
        AppleIDSignInStage.allCases.first { status(for: $0) == .active }
    }

    public var completedCount: Int {
        statuses.filter { $0 == .completed }.count
    }

    public var percentage: Int {
        completedCount * 100 / AppleIDSignInStage.allCases.count
    }

    public var isComplete: Bool { completedCount == AppleIDSignInStage.allCases.count }
    public var hasFailure: Bool { statuses.contains(.failed) }

    /// `false` while every stage is still pending, so an idle sign-in form can hide its progress card
    /// and reveal it only once a stage starts, completes, or fails.
    public var hasActivity: Bool { statuses.contains { $0 != .pending } }

    public func status(for stage: AppleIDSignInStage) -> AppleIDSignInStageStatus {
        statuses[stage.rawValue]
    }

    public func failureMessage(for stage: AppleIDSignInStage) -> String? {
        failureMessages[stage.rawValue]
    }

    @discardableResult
    public mutating func start(_ stage: AppleIDSignInStage) -> Bool {
        guard status(for: stage) == .pending,
            AppleIDSignInStage.allCases.prefix(stage.rawValue)
                .allSatisfy({ status(for: $0) == .completed })
        else { return false }
        statuses[stage.rawValue] = .active
        return true
    }

    @discardableResult
    public mutating func complete(_ stage: AppleIDSignInStage) -> Bool {
        let currentStatus = status(for: stage)
        let maySkipOptionalTwoFactor = stage == .twoFactorSecurityCheck && currentStatus == .pending
        guard currentStatus == .active || maySkipOptionalTwoFactor,
            AppleIDSignInStage.allCases.prefix(stage.rawValue)
                .allSatisfy({ status(for: $0) == .completed })
        else { return false }
        statuses[stage.rawValue] = .completed
        return true
    }

    @discardableResult
    public mutating func failActiveStage(
        message: String,
        fallback: AppleIDSignInStage = .deviceIdentityVerification
    ) -> AppleIDSignInStage {
        let stage = activeStage ?? fallback
        statuses[stage.rawValue] = .failed
        failureMessages[stage.rawValue] = message
        return stage
    }

    public mutating func reset() {
        statuses = Array(repeating: .pending, count: AppleIDSignInStage.allCases.count)
        failureMessages = Array(repeating: nil, count: AppleIDSignInStage.allCases.count)
    }
}
