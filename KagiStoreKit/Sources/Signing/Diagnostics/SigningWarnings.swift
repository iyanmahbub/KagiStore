//
//  SigningWarnings.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Non-fatal observations a signing run attaches to its result so the
/// report can surface them: inputs that expire soon, wildcard profiles,
/// and requested entitlements the profile will not grant.
public enum SigningWarnings {
    /// Validity left under which an input raises a warning.
    public static let expiryWindow: TimeInterval = 14 * 24 * 60 * 60

    /// Collects the warnings `request` warrants, in a stable order.
    public static func collect(for request: SigningRequest) throws -> [String] {
        try collect(
            identityExpiration: request.identity.notAfter,
            profile: request.profile,
            requested: request.entitlementOverrides.propertyListValues())
    }

    /// The same collection over plain inputs, so the rules can be
    /// exercised without building a full request.
    static func collect(
        identityExpiration: Date?,
        profile: ProvisioningProfile,
        requested: [String: Any]
    ) -> [String] {
        var warnings: [String] = []
        let now = Date()

        if let notAfter = identityExpiration,
            notAfter.timeIntervalSince(now) < expiryWindow
        {
            warnings.append(
                "The signing certificate expires \(Self.relative(notAfter, now: now)).")
        }
        if profile.expirationDate.timeIntervalSince(now) < expiryWindow {
            warnings.append(
                "The provisioning profile expires \(Self.relative(profile.expirationDate, now: now)).")
        }
        if let pattern = profile.applicationIdentifier,
            pattern.contains("*")
        {
            warnings.append(
                "The provisioning profile uses a wildcard App ID (\(pattern)).")
        }

        // Requested extras the profile will not grant are dropped at
        // resolve time; naming them keeps the drop visible instead of
        // silent.
        let granted = profile.entitlements
        let ungranted = requested.keys.filter { key in
            key != "application-identifier"
                && key != "com.apple.application-identifier"
                && granted[key] == nil
        }.sorted()
        if !ungranted.isEmpty {
            let count = ungranted.count
            warnings.append(
                "The profile does not grant \(count) requested entitlement"
                    + "\(count == 1 ? "" : "s"): "
                    + ungranted.joined(separator: ", ") + ".")
        }
        return warnings
    }

    private static func relative(_ date: Date, now: Date) -> String {
        let days = max(Int(date.timeIntervalSince(now) / (24 * 60 * 60)) + 1, 1)
        return "in about \(days) day\(days == 1 ? "" : "s")"
    }
}
