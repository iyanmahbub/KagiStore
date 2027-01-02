//
//  SigningAccountPreference.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Which Apple account signs which app.
///
/// A single active account is the wrong shape once a person holds two: a work ID
/// that owns one app's App ID and a personal one that owns another do not swap
/// cleanly, and swapping the global selection before every refresh is how the
/// wrong account ends up signing the wrong package. The preference below keeps one
/// default and an override per bundle identifier, so the choice is made once, per
/// app, and stays visible.
///
/// Nothing here authenticates, authorises or signs. It answers one question —
/// "which account should be offered for this app?" — and names where the answer
/// came from, so a screen can show `override` differently from `default`.
public struct SigningAccountPreference: Equatable, Sendable, Codable {
    /// The account used when no override exists. `nil` means "nothing chosen yet".
    public var defaultAccountID: String?
    /// Overrides, keyed by the bundle identifier of the app being signed.
    public private(set) var perApp: [String: String]

    public init(defaultAccountID: String? = nil, perApp: [String: String] = [:]) {
        self.defaultAccountID = defaultAccountID
        self.perApp = perApp.filter { !$0.key.isEmpty && !$0.value.isEmpty }
    }

    /// Why an account was chosen.
    public enum Source: String, Sendable, Equatable {
        /// An override for this app.
        case appOverride = "app"
        /// The account this device treats as its default.
        case defaultAccount = "default"
        /// Nothing is chosen, or the chosen account is gone.
        case none
    }

    /// The account for an app, and where the choice came from.
    ///
    /// `available` is the set of account identifiers this device still holds. An
    /// override that points at an account which was signed out is reported as
    /// `none` rather than silently falling back: signing with an account the user
    /// did not choose is worse than asking again.
    public func selection(
        for bundleIdentifier: String, available: Set<String>
    ) -> (accountID: String?, source: Source) {
        if let override = perApp[bundleIdentifier] {
            if available.isEmpty || available.contains(override) {
                return (override, .appOverride)
            }
            return (nil, .none)
        }
        if let fallback = defaultAccountID, available.isEmpty || available.contains(fallback) {
            return (fallback, .defaultAccount)
        }
        return (nil, .none)
    }

    /// Sets an override. Passing `nil` removes it, which returns the app to the
    /// default rather than pinning it to whatever was active at the time.
    public mutating func setAccount(_ accountID: String?, for bundleIdentifier: String) {
        guard !bundleIdentifier.isEmpty else { return }
        guard let accountID, !accountID.isEmpty else {
            perApp.removeValue(forKey: bundleIdentifier)
            return
        }
        perApp[bundleIdentifier] = accountID
    }

    /// Removes an account entirely — used when an account is signed out.
    ///
    /// Overrides that named it are dropped, and the default is cleared, so the
    /// preference cannot keep pointing at a session that no longer exists.
    public mutating func forgetAccount(_ accountID: String) {
        perApp = perApp.filter { $0.value != accountID }
        if defaultAccountID == accountID {
            defaultAccountID = nil
        }
    }

    /// Bundle identifiers that carry an override, in a stable order.
    public var overriddenApps: [String] {
        perApp.keys.sorted()
    }

    /// True when the preference cannot change any outcome, so it need not be saved.
    public var isEmpty: Bool {
        perApp.isEmpty && defaultAccountID == nil
    }
}
