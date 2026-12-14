// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Pure formatting and validation shared by app shortcuts and their tests.
public struct ShortcutActionCoordinator: Sendable {
    public enum ActionError: Error, Equatable, Sendable {
        case invalidURL
    }

    public init() {}

    public func validatedIPAURL(_ url: URL) throws -> URL {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty,
              !url.absoluteString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              components.user == nil, components.password == nil else {
            throw ActionError.invalidURL
        }
        return url
    }

    public func daysRemaining(until expiry: Date, now: Date) -> Int {
        Int(ceil(expiry.timeIntervalSince(now) / 86_400))
    }

    public func appStatus(bundleIdentifier: String, expirationDate: Date?, isDeactivated: Bool, now: Date) -> String {
        let expiry = expirationDate.map { "\(daysRemaining(until: $0, now: now)) days remaining" }
            ?? "expiry unavailable"
        return "\(bundleIdentifier) — \(expiry) — \(isDeactivated ? "deactivated" : "active")"
    }

    public func refreshSummary(renewed: Int, skipped: Int, failed: Int) -> String {
        "Refresh complete: \(renewed) renewed, \(skipped) skipped, \(failed) failed."
    }
}
