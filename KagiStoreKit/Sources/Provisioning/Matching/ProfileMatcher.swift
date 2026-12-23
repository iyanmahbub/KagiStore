//
//  ProfileMatcher.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Per-bundle provisioning-profile matching.
///
/// The main app and every `.appex` extension are authorized
/// independently: each bundle identifier must find a profile in the
/// set that covers it. The main app's profile never authorizes an
/// extension by association — a wildcard profile covers an extension
/// only because its own pattern matches, and an explicit profile
/// covers an extension only when its App ID is that extension's.
public struct ProfileMatcher: Sendable {
    /// Profiles that may authorize bundles in this match run.
    public let profiles: [ProvisioningProfile]

    public init(profiles: [ProvisioningProfile]) {
        self.profiles = profiles
    }

    /// The best profile covering `bundleIdentifier`: an exact App ID
    /// match wins over a wildcard; among profiles of the same kind, the
    /// one expiring soonest is selected.
    public func covering(_ bundleIdentifier: String) -> ProvisioningProfile? {
        Self.preferredMatches(for: bundleIdentifier, among: profiles)
            .min { $0.expirationDate < $1.expirationDate }
    }

    /// Explains why no usable profile can authorize one bundle. The full
    /// App ID and each relevant profile's rejection reason are retained so a
    /// signing failure points to the extension rather than suggesting it was
    /// omitted from the archive.
    static func mismatchExplanation(
        for bundleIdentifier: String,
        among profiles: [ProvisioningProfile],
        now: Date = Date()
    ) -> String {
        let covering = profiles.filter { $0.covers(bundleIdentifier: bundleIdentifier) }
        guard !covering.isEmpty else {
            guard !profiles.isEmpty else {
                return "No imported provisioning profile covers bundle identifier \(bundleIdentifier)."
            }
            let candidates = profiles
                .map { "\($0.name) [\($0.applicationIdentifier ?? "<missing application-identifier>")]" }
                .sorted()
            return "No imported provisioning profile covers bundle identifier \(bundleIdentifier). "
                + "Available profile App IDs: " + candidates.joined(separator: "; ") + "."
        }
        let failures = covering.map { profile -> String in
            let reason: String
            if !profile.signatureVerified {
                reason = "CMS signature or Apple trust chain is unverified"
            } else if let creationDate = profile.creationDate, creationDate > now {
                reason = "not valid until \(creationDate.formatted(date: .abbreviated, time: .shortened))"
            } else if profile.expirationDate <= now {
                reason = "expired \(profile.expirationDate.formatted(date: .abbreviated, time: .omitted))"
            } else {
                reason = "not valid under the profile policy"
            }
            return "\(profile.name) (\(reason))"
        }
        return "Profiles covering \(bundleIdentifier) cannot authorize it: "
            + failures.joined(separator: "; ") + "."
    }

    /// The shared policy for selecting profile candidates. An exact App
    /// ID takes precedence; otherwise only valid profiles whose own
    /// application identifier covers the bundle are returned.
    public static func preferredMatches(
        for bundleIdentifier: String,
        among profiles: [ProvisioningProfile]
    ) -> [ProvisioningProfile] {
        let covering = profiles.filter {
            $0.isValid() && $0.covers(bundleIdentifier: bundleIdentifier)
        }
        let exact = covering.filter {
            $0.applicationIdentifier
                == "\($0.applicationIdentifierPrefix ?? "").\(bundleIdentifier)"
        }
        return exact.isEmpty ? covering : exact
    }

    /// Validates the main identifier and every extension identifier
    /// against the set. Returns the profile chosen for each
    /// identifier; throws when any identifier is left uncovered.
    public func validate(
        mainIdentifier: String,
        extensionIdentifiers: [String]
    ) throws -> [String: ProvisioningProfile] {
        var resolved: [String: ProvisioningProfile] = [:]
        for identifier in [mainIdentifier] + extensionIdentifiers {
            let preferred = Self.preferredMatches(
                for: identifier, among: profiles)
            guard !preferred.isEmpty else {
                throw MatchError.uncovered(identifier: identifier)
            }
            guard preferred.count == 1, let profile = preferred.first else {
                throw MatchError.ambiguous(identifier: identifier)
            }
            resolved[identifier] = profile
        }
        return resolved
    }

    public enum MatchError: Error, Equatable {
        /// No profile in the set covers this bundle identifier —
        /// including the case where only the main app's profile exists
        /// and an extension needs its own.
        case uncovered(identifier: String)
        case ambiguous(identifier: String)
    }
}
