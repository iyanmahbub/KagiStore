//
//  EntitlementsPolicy.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Decides which entitlements a signed binary ends up with.
///
/// The rule is conservative: a signed app may only carry entitlements its
/// provisioning profile grants, keyed to the exact bundle identifier being
/// signed. Requested extras are honored when the profile allows them and
/// dropped silently otherwise — a dropped capability degrades the app, while
/// a granted-but-uncovered entitlement fails the install outright.
public enum EntitlementsPolicy {
    public enum PolicyError: Error, Equatable {
        case profileDoesNotCover(bundleIdentifier: String, pattern: String)
        case profileExpired(Date)
        case missingTeamIdentifier
        case unsupportedEntitlementValue
    }

    /// Builds the entitlements plist for one signed binary.
    ///
    /// - Parameters:
    ///   - profile: the provisioning profile the package is signed with.
    ///   - bundleIdentifier: the bundle identifier of the binary being
    ///     signed (the app's, or an extension's).
    ///   - requested: extra capabilities the user or the app asked for; each
    ///     is kept only when the profile also grants it.
    ///   - increaseMemoryLimit: adds the increased-memory-limit capability
    ///     when the profile carries it.
    public static func resolve(
        profile: ProvisioningProfile,
        bundleIdentifier: String,
        requested: [String: Any] = [:],
        increaseMemoryLimit: Bool = false,
        appGroups: Set<String>? = nil
    ) throws -> [String: Any] {
        guard profile.isValid() else {
            throw PolicyError.profileExpired(profile.expirationDate)
        }
        guard profile.covers(bundleIdentifier: bundleIdentifier) else {
            throw PolicyError.profileDoesNotCover(
                bundleIdentifier: bundleIdentifier,
                pattern: profile.applicationIdentifier ?? "<missing>")
        }

        let granted = profile.entitlements
        guard let seed = profile.applicationSeed ?? granted["team-identifier"] as? String,
            !seed.isEmpty
        else {
            throw PolicyError.missingTeamIdentifier
        }

        var result: [String: Any] = [:]

        // Carry over every capability the profile grants, normalizing the
        // application identifier to the exact bundle being signed.
        for (key, value) in granted {
            if key == "application-identifier" || key == "com.apple.application-identifier" {
                result["application-identifier"] = "\(seed).\(bundleIdentifier)"
                continue
            }
            // Wildcard grants (`TEAM.*`, ubiquitous-store identifiers)
            // must name the exact bundle once signed. Associated
            // domains keep their own host wildcards, and keychain
            // groups are normalized by the dedicated pass below.
            if key == "com.apple.developer.associated-domains"
                || key == "keychain-access-groups"
            {
                result[key] = value
            } else {
                result[key] = expandingWildcards(value, bundleIdentifier: bundleIdentifier)
            }
        }

        // The team identifier must be present even when the profile omits it
        // from entitlements (older profiles only list it at the top level).
        if result["team-identifier"] == nil, let team = profile.teamIdentifiers.first {
            result["team-identifier"] = team
        }

        // Requested extras are intersected with the grant: asking for a
        // capability the profile does not carry must not fail the install.
        for (key, value) in requested
        where key != "application-identifier"
            && key != "com.apple.application-identifier"
        {
            if granted[key] != nil {
                result[key] = value
            }
        }

        if increaseMemoryLimit,
            granted["com.apple.developer.kernel.increased-memory-limit"] != nil
        {
            result["com.apple.developer.kernel.increased-memory-limit"] = true
        }

        // App-group selection narrows the profile's grant to the groups the
        // user picked; anything outside the grant is dropped like any other
        // ungranted capability.
        if let selection = appGroups,
            let grantedGroups = result["com.apple.security.application-groups"] as? [String]
        {
            let allowed = grantedGroups.filter { selection.contains($0) }
            if allowed.isEmpty {
                result.removeValue(forKey: "com.apple.security.application-groups")
            } else {
                result["com.apple.security.application-groups"] = allowed
            }
        }

        // A profile may grant keychain groups as a wildcard (`TEAM.*`);
        // the signed binary must carry the exact application identifier
        // instead of the pattern.
        if let groups = result["keychain-access-groups"] as? [String] {
            let expanded = groups.map { group -> String in
                group.hasSuffix(".*")
                    ? (result["application-identifier"] as? String ?? group)
                    : group
            }
            result["keychain-access-groups"] = expanded
        }

        return result
    }

    /// Substitutes the bundle identifier for `*` inside a granted
    /// value, recursing through arrays and dictionaries.
    private static func expandingWildcards(
        _ value: Any,
        bundleIdentifier: String
    ) -> Any {
        switch value {
        case let string as String:
            return string.contains("*")
                ? string.replacingOccurrences(of: "*", with: bundleIdentifier)
                : string
        case let array as [Any]:
            return array.map { expandingWildcards($0, bundleIdentifier: bundleIdentifier) }
        case let dictionary as [String: Any]:
            return dictionary.mapValues {
                expandingWildcards($0, bundleIdentifier: bundleIdentifier)
            }
        default:
            return value
        }
    }

    /// Serializes resolved entitlements to the binary plist embedded in the
    /// signature.
    public static func encode(_ entitlements: [String: Any]) throws -> Data {
        try PropertyListSerialization.data(
            fromPropertyList: entitlements,
            format: .binary, options: 0)
    }

    /// Encodes resolved entitlements as the DER document the signature's
    /// DER-entitlements slot carries: a SET holding version `1` and the
    /// entitlement dictionary, with dictionary keys sorted, strings as
    /// UTF8, booleans as ASN.1 BOOL, and arrays as sequences.
    public static func encodeDER(_ entitlements: [String: Any]) throws -> Data {
        var inner = Data([0x02, 0x01, 0x01])
        inner.append(try derValue(entitlements))
        return Data([0x70]) + derLength(inner.count) + inner
    }

    private static func derValue(_ value: Any) throws -> Data {
        if let number = value as? NSNumber,
            CFGetTypeID(number) == CFBooleanGetTypeID()
        {
            return Data([0x01, 0x01, number.boolValue ? 0xFF : 0x00])
        }
        if let string = value as? String {
            let bytes = Data(string.utf8)
            return Data([0x0C]) + derLength(bytes.count) + bytes
        }
        if let number = value as? NSNumber {
            let bytes = derInteger(number.int64Value)
            return Data([0x02]) + derLength(bytes.count) + bytes
        }
        if let data = value as? Data {
            return Data([0x04]) + derLength(data.count) + data
        }
        if let array = value as? [Any] {
            var inner = Data()
            for element in array {
                inner.append(try derValue(element))
            }
            return Data([0x30]) + derLength(inner.count) + inner
        }
        if let dictionary = value as? [String: Any] {
            var inner = Data()
            for key in dictionary.keys.sorted() {
                var pair = Data([0x0C]) + derLength(key.count) + Data(key.utf8)
                pair.append(try derValue(dictionary[key] ?? ""))
                inner.append(Data([0x30]) + derLength(pair.count) + pair)
            }
            return Data([0xB0]) + derLength(inner.count) + inner
        }
        throw PolicyError.unsupportedEntitlementValue
    }

    private static func derInteger(_ value: Int64) -> Data {
        var bytes = Data()
        var remaining = UInt64(bitPattern: value)
        repeat {
            bytes.insert(UInt8(truncatingIfNeeded: remaining), at: 0)
            remaining >>= 8
        } while remaining > 0
        if let first = bytes.first, first & 0x80 != 0 {
            bytes.insert(0x00, at: 0)
        }
        return bytes
    }

    private static func derLength(_ count: Int) -> Data {
        if count < 0x80 {
            return Data([UInt8(count)])
        }
        if count < 0x100 {
            return Data([0x81, UInt8(count)])
        }
        return Data([0x82, UInt8(count >> 8), UInt8(count & 0xFF)])
    }

    /// The keys a profile grants, for the certificates UI.
    public static func grantedKeys(of profile: ProvisioningProfile) -> [String] {
        profile.entitlements.keys.sorted()
    }
}
