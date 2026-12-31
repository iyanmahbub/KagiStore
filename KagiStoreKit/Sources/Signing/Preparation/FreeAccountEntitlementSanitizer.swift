//
//  FreeAccountEntitlementSanitizer.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Drops the entitlements a free Apple Account cannot be granted.
///
/// A package built for a paid team routinely asks for capabilities a personal
/// team will never be issued — iCloud containers, HealthKit, an Apple Pay
/// merchant identifier. `EntitlementsPolicy` is right to refuse those: a
/// signature carrying an entitlement the profile does not grant is rejected by
/// `installd` at launch, long after the user waited for a sign.
///
/// This type is the step before that refusal. Given the request and what the
/// selected profile actually grants, it removes the keys a free account cannot
/// carry, narrows a production push environment to development, and returns the
/// reason for each change so the console can print it. Nothing is invented: a
/// key is only ever removed or narrowed, never added, and a key the profile
/// already grants is left exactly as it was — the profile is the authority, not
/// this table.
public struct FreeAccountEntitlementSanitizer: Sendable {

    /// Why a key was changed.
    public enum Cause: String, Sendable, CaseIterable {
        /// Apple issues this capability to paid memberships only.
        case paidMembershipOnly
        /// A free profile carries a development push environment, not production.
        case productionPush
        /// The key only means something in an App Store submission.
        case appStoreOnly

        /// One clause for the report.
        public var explanation: String {
            switch self {
            case .paidMembershipOnly:
                return "Apple grants this capability to paid memberships only"
            case .productionPush:
                return "a free profile carries the development push environment"
            case .appStoreOnly:
                return "this key only applies to an App Store submission"
            }
        }
    }

    /// One change, with the value that was there before it.
    public struct Removal: Sendable, Equatable, Identifiable {
        /// The entitlement key that changed.
        public let key: String
        /// The cause, which decides whether the key was removed or narrowed.
        public let cause: Cause
        /// A short description of the previous value, when it had one.
        public let previousValue: String?

        public var id: String { key }

        public init(key: String, cause: Cause, previousValue: String? = nil) {
            self.key = key
            self.cause = cause
            self.previousValue = previousValue
        }

        /// `com.apple.developer.healthkit — Apple grants …`.
        public var explanation: String {
            let value = previousValue.map { " (was \($0))" } ?? ""
            return "\(key)\(value) — \(cause.explanation)"
        }
    }

    /// The sanitized request and everything that changed on the way.
    public struct Report: Sendable, Equatable {
        /// What may be applied to a signature on a free account.
        public let entitlements: EntitlementOverrides
        /// Every change, in the order the keys were found.
        public let removals: [Removal]

        public init(entitlements: EntitlementOverrides, removals: [Removal]) {
            self.entitlements = entitlements
            self.removals = removals
        }

        /// True when the request needed no change.
        public var isUnchanged: Bool { removals.isEmpty }

        /// One line for the signing console, or an empty string when nothing changed.
        public var summary: String {
            guard !removals.isEmpty else { return "" }
            let names = removals.map(\.key).joined(separator: ", ")
            let noun = removals.count == 1 ? "entitlement" : "entitlements"
            return "Adjusted \(removals.count) \(noun) for a free Apple Account: \(names)."
        }
    }

    /// Keys Apple issues to paid memberships only.
    ///
    /// The list is deliberately short and unambiguous: a capability that might be
    /// granted to a personal team stays, because removing a grant that exists
    /// would change what the app may do, and this type only ever subtracts what
    /// cannot work.
    public static let paidMembershipOnlyKeys: Set<String> = [
        "com.apple.developer.icloud-container-identifiers",
        "com.apple.developer.icloud-container-environment",
        "com.apple.developer.icloud-services",
        "com.apple.developer.ubiquity-kvstore-identifier",
        "com.apple.developer.ubiquity-container-identifiers",
        "com.apple.developer.healthkit",
        "com.apple.developer.homekit",
        "com.apple.developer.siri",
        "com.apple.developer.associated-domains",
        "com.apple.developer.in-app-payments",
        "com.apple.developer.pass-type-identifiers",
        "com.apple.developer.networking.networkextension",
        "com.apple.developer.networking.multipath",
        "com.apple.developer.networking.vpn.api",
        "com.apple.developer.push-to-talk",
        "com.apple.developer.classkit.context",
        "com.apple.developer.endpoint-security.client",
        "com.apple.developer.applesignin",
    ]

    /// Keys that only mean something in an App Store submission.
    public static let appStoreOnlyKeys: Set<String> = [
        "beta-reports-active"
    ]

    public init() {}

    /// Sanitize a request.
    ///
    /// - Parameters:
    ///   - requested: the entitlements the caller asked for.
    ///   - profileGrants: the keys the selected profile grants. A requested key
    ///     in this set is never touched, whatever the table says.
    public func sanitize(
        _ requested: EntitlementOverrides,
        profileGrants: Set<String> = []
    ) -> Report {
        guard let original = try? requested.propertyListValues() else {
            // An unreadable request is not this type's to repair: it stays as it
            // is, and the policy that needs a dictionary refuses it by name.
            return Report(entitlements: requested, removals: [])
        }

        var values = original
        var removals: [Removal] = []
        // Profile order is not stable across requests; sorting the keys keeps the
        // report deterministic, which is what makes it testable and readable.
        for key in original.keys.sorted() {
            if profileGrants.contains(key) { continue }

            if Self.paidMembershipOnlyKeys.contains(key) {
                values.removeValue(forKey: key)
                removals.append(
                    Removal(
                        key: key, cause: .paidMembershipOnly,
                        previousValue: Self.describe(original[key])))
                continue
            }

            if Self.appStoreOnlyKeys.contains(key) {
                values.removeValue(forKey: key)
                removals.append(
                    Removal(
                        key: key, cause: .appStoreOnly,
                        previousValue: Self.describe(original[key])))
                continue
            }

            if key == "aps-environment",
                let environment = original[key] as? String,
                environment.caseInsensitiveCompare("production") == .orderedSame
            {
                values[key] = "development"
                removals.append(
                    Removal(key: key, cause: .productionPush, previousValue: environment))
            }
        }

        guard !removals.isEmpty else {
            return Report(entitlements: requested, removals: [])
        }
        // The filtered dictionary came from a valid property list and only lost
        // or narrowed values, so it round-trips; an empty result stays empty
        // rather than becoming an invalid snapshot.
        return Report(entitlements: EntitlementOverrides(values), removals: removals)
    }

    /// A value short enough for one line of console output.
    static func describe(_ value: Any?) -> String? {
        switch value {
        case let text as String:
            return text
        case let number as NSNumber:
            return number.stringValue
        case let list as [Any]:
            return "\(list.count) item" + (list.count == 1 ? "" : "s")
        case let map as [String: Any]:
            return "\(map.count) key" + (map.count == 1 ? "" : "s")
        case .none:
            return nil
        default:
            return "a value"
        }
    }
}
