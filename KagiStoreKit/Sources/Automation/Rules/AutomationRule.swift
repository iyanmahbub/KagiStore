//
//  AutomationRule.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// A named automation: when it fires and what it asks the app to do.
/// Evaluation is pure — the executor maps actions onto stores.
public struct AutomationRule: Codable, Hashable, Sendable, Identifiable {
    public enum Trigger: String, Codable, Sendable {
        case appLaunched
        case sourceRefreshed
        case profileNearExpiry
        case downloadFinished
    }

    public enum Action: String, Codable, Sendable {
        case refreshSources
        case checkUpdates
        case notify
        case startQueuedDownloads
    }

    public let id: UUID
    public var name: String
    public var trigger: Trigger
    public var action: Action
    public var isEnabled: Bool

    public init(
        id: UUID = UUID(), name: String, trigger: Trigger,
        action: Action, isEnabled: Bool = true
    ) {
        self.id = id
        self.name = name
        self.trigger = trigger
        self.action = action
        self.isEnabled = isEnabled
    }

    /// Whether this rule should run for `event` — enabled and
    /// matching trigger.
    public func shouldFire(on event: Trigger) -> Bool {
        isEnabled && trigger == event
    }
}
