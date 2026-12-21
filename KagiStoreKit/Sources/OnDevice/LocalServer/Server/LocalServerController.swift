//
//  LocalServerController.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Health view of the loopback install server. The controller holds
/// status only; starting and stopping the sockets stay with the
/// server implementation this observes.
public struct LocalServerController: Sendable {
    public struct Health: Equatable, Sendable {
        public let isRunning: Bool
        public let lastStatus: String?
        public let recentEventCount: Int

        public init(
            isRunning: Bool, lastStatus: String? = nil,
            recentEventCount: Int = 0
        ) {
            self.isRunning = isRunning
            self.lastStatus = lastStatus
            self.recentEventCount = recentEventCount
        }
    }

    public init() {}

    /// Derives a health snapshot from the server's observable facts.
    public func health(
        isRunning: Bool,
        recentStatuses: [String]
    ) -> Health {
        Health(
            isRunning: isRunning,
            lastStatus: recentStatuses.last,
            recentEventCount: recentStatuses.count)
    }

    /// Whether installation over the local server is possible right
    /// now: running and not reporting an error as its last status.
    public func acceptsInstalls(_ health: Health) -> Bool {
        guard health.isRunning else { return false }
        guard let last = health.lastStatus else { return true }
        return !last.lowercased().contains("error")
    }
}
