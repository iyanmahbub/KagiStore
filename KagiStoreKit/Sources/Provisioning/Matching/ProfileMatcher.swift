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
    /// match wins over a wildcard, the earliest expiry wins ties.
    public func covering(_ bundleIdentifier: String) -> ProvisioningProfile? {
        let matches = profiles.filter {
            $0.isValid() && $0.covers(bundleIdentifier: bundleIdentifier)
        }
        let exact = matches.filter {
            ($0.applicationIdentifier ?? "") == "\($0.applicationSeed ?? "").\(bundleIdentifier)"
        }
        let pool = exact.isEmpty ? matches : exact
        return pool.min { $0.expirationDate < $1.expirationDate }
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
            let matching = profiles.filter {
                $0.isValid() && $0.covers(bundleIdentifier: identifier)
            }
            let exact = matching.filter {
                $0.applicationIdentifier
                    == "\($0.applicationSeed ?? "").\(identifier)"
            }
            let preferred = exact.isEmpty ? matching : exact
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
