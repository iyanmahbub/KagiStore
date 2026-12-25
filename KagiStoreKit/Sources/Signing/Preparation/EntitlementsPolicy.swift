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
/// signed. Every explicit request must be authorized; missing keys, values
/// outside a grant and ungranted app groups fail before a signed output is
/// produced. Unrequested profile grants are carried forward.
public enum EntitlementsPolicy {
    public enum PolicyError: Error, Equatable {
        case profileDoesNotCover(bundleIdentifier: String, pattern: String)
        case profileExpired(Date)
        case missingTeamIdentifier
        case unsupportedEntitlementValue
        case entitlementNotGranted(key: String)
        case signedIdentityMismatch(key: String)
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
        guard let seed = profile.applicationIdentifierPrefix,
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

        // Explicit requests may narrow a profile grant, never widen it.
        // Identity keys are derived from the authenticated profile and target;
        // a request cannot silently replace them with an inconsistent value.
        let derivedKeys: Set<String> = [
            "application-identifier",
            "com.apple.application-identifier",
            "team-identifier",
            "com.apple.developer.team-identifier",
        ]
        for (key, value) in requested {
            if derivedKeys.contains(key) {
                let expected = key.contains("team-identifier")
                    ? (profile.teamIdentifiers.first ?? (granted[key] as? String))
                    : "\(seed).\(bundleIdentifier)"
                guard let expected, let requestedValue = value as? String,
                    requestedValue == expected
                else { throw PolicyError.signedIdentityMismatch(key: key) }
                result[key] = expected
                continue
            }
            guard let allowed = granted[key] else {
                throw PolicyError.entitlementNotGranted(key: key)
            }
            let candidate: Any
            let grant: Any
            if key == "com.apple.security.application-groups" {
                guard let groups = value as? [String],
                    groups.allSatisfy({ !$0.isEmpty && !$0.contains("*") })
                else { throw PolicyError.entitlementNotGranted(key: key) }
            }
            if key == "keychain-access-groups" {
                guard let groups = value as? [String], let grantedGroups = allowed as? [String] else {
                    throw PolicyError.entitlementNotGranted(key: key)
                }
                candidate = try Self.keychainGroups(
                    groups, applicationIdentifierPrefix: seed,
                    legacyPrefixes: Set(profile.teamIdentifiers))
                grant = try Self.keychainGroups(
                    grantedGroups, applicationIdentifierPrefix: seed,
                    legacyPrefixes: Set(profile.teamIdentifiers))
            } else {
                candidate = value
                grant = allowed
            }
            guard Self.value(candidate, isGrantedBy: grant) else {
                throw PolicyError.entitlementNotGranted(key: key)
            }
            result[key] = candidate
        }

        if increaseMemoryLimit {
            let key = "com.apple.developer.kernel.increased-memory-limit"
            guard let allowed = granted[key], Self.value(true, isGrantedBy: allowed) else {
                throw PolicyError.entitlementNotGranted(key: key)
            }
            result[key] = true
        }

        // A nonempty explicit selection must be wholly authorized. An empty
        // selection intentionally removes an existing grant; it requests none.
        if let selection = appGroups {
            let key = "com.apple.security.application-groups"
            if selection.isEmpty {
                result.removeValue(forKey: key)
            } else {
                guard selection.allSatisfy({ Self.grantsAppGroup($0, in: profile) }) else {
                    throw PolicyError.entitlementNotGranted(key: key)
                }
                result[key] = selection.sorted()
            }
        }

        // A profile may grant keychain groups as a wildcard (`TEAM.*`);
        // the signed binary must carry the exact application identifier
        // instead of the pattern.
        if let raw = result["keychain-access-groups"] {
            guard let groups = raw as? [String] else {
                throw PolicyError.entitlementNotGranted(key: "keychain-access-groups")
            }
            let canonical = try Self.keychainGroups(
                groups, applicationIdentifierPrefix: seed,
                legacyPrefixes: Set(profile.teamIdentifiers))
            result["keychain-access-groups"] = canonical.map { group in
                group == seed + ".*" ? seed + "." + bundleIdentifier : group
            }
        }

        return result
    }

    /// Validates an already-authenticated profile's final signed entitlements.
    /// The caller must separately establish CMS trust, profile validity,
    /// bundle coverage, selected certificate membership and device eligibility.
    static func validateFinalGrantSubset(
        _ signed: [String: Any],
        granted: [String: Any],
        applicationIdentifierPrefix: String,
        teamIdentifier: String,
        bundleIdentifier: String
    ) throws {
        let expectedApplicationIdentifier =
            applicationIdentifierPrefix + "." + bundleIdentifier
        guard signed["application-identifier"] as? String == expectedApplicationIdentifier else {
            throw PolicyError.signedIdentityMismatch(key: "application-identifier")
        }
        if let rawValue = signed["com.apple.application-identifier"],
            (rawValue as? String) != expectedApplicationIdentifier
        {
            throw PolicyError.signedIdentityMismatch(
                key: "com.apple.application-identifier")
        }
        guard signed["team-identifier"] as? String == teamIdentifier else {
            throw PolicyError.signedIdentityMismatch(key: "team-identifier")
        }
        if let rawValue = signed["com.apple.developer.team-identifier"],
            (rawValue as? String) != teamIdentifier
        {
            throw PolicyError.signedIdentityMismatch(
                key: "com.apple.developer.team-identifier")
        }

        for (key, value) in signed where key != "application-identifier"
            && key != "com.apple.application-identifier"
            && key != "team-identifier"
            && key != "com.apple.developer.team-identifier"
        {
            guard let allowed = granted[key] else {
                throw PolicyError.entitlementNotGranted(key: key)
            }
            if key == "keychain-access-groups" {
                guard let groups = value as? [String], let grantedGroups = allowed as? [String],
                    groups.allSatisfy({ $0.hasPrefix(applicationIdentifierPrefix + ".") })
                else { throw PolicyError.entitlementNotGranted(key: key) }
                let canonicalSigned = try Self.keychainGroups(
                    groups, applicationIdentifierPrefix: applicationIdentifierPrefix,
                    legacyPrefixes: [teamIdentifier])
                let canonicalGrant = try Self.keychainGroups(
                    grantedGroups, applicationIdentifierPrefix: applicationIdentifierPrefix,
                    legacyPrefixes: [teamIdentifier])
                guard canonicalSigned == groups, !groups.contains(applicationIdentifierPrefix + ".*"),
                    Self.value(groups, isGrantedBy: canonicalGrant) else {
                    throw PolicyError.entitlementNotGranted(key: key)
                }
                continue
            }
            guard Self.value(value, isGrantedBy: allowed) else {
                throw PolicyError.entitlementNotGranted(key: key)
            }
        }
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

    /// Rebinds a requested keychain group from a legacy Team ID prefix (or
    /// an unprefixed group) to the profile's actual App ID prefix.
    private static func keychainGroups(
        _ groups: [String],
        applicationIdentifierPrefix: String,
        legacyPrefixes: Set<String>
    ) throws -> [String] {
        try groups.map { group in
            guard !group.isEmpty, !group.hasPrefix("."), !group.hasSuffix("."),
                !group.contains(".."), !group.contains("/")
            else { throw PolicyError.entitlementNotGranted(key: "keychain-access-groups") }
            if group.hasPrefix(applicationIdentifierPrefix + ".") { return group }
            if let prefixRange = group.range(
                of: "^[A-Z0-9]{10}\\.", options: .regularExpression)
            {
                let prefix = String(group[..<prefixRange.upperBound].dropLast())
                guard legacyPrefixes.contains(prefix) else {
                    throw PolicyError.entitlementNotGranted(key: "keychain-access-groups")
                }
                return applicationIdentifierPrefix + "." + String(group[prefixRange.upperBound...])
            }
            if let dot = group.firstIndex(of: ".") {
                let prefix = String(group[..<dot])
                if legacyPrefixes.contains(prefix) {
                    return applicationIdentifierPrefix + "." + String(group[group.index(after: dot)...])
                }
                if !prefix.isEmpty, prefix.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) }) {
                    throw PolicyError.entitlementNotGranted(key: "keychain-access-groups")
                }
            }
            return applicationIdentifierPrefix + "." + group
        }
    }

    /// Whether every requested value is within the profile grant. A terminal
    /// wildcard is a prefix grant; arrays are checked element by element.
    private static func value(_ requested: Any, isGrantedBy allowed: Any) -> Bool {
        if let requestedNumber = requested as? NSNumber,
            CFGetTypeID(requestedNumber) == CFBooleanGetTypeID()
        {
            guard let allowedNumber = allowed as? NSNumber,
                CFGetTypeID(allowedNumber) == CFBooleanGetTypeID()
            else { return false }
            return !requestedNumber.boolValue || allowedNumber.boolValue
        }
        if let allowedNumber = allowed as? NSNumber,
            CFGetTypeID(allowedNumber) == CFBooleanGetTypeID()
        {
            return false
        }
        if let requestedValues = requested as? [Any],
            let allowedValues = allowed as? [Any]
        {
            return requestedValues.allSatisfy { requestedValue in
                allowedValues.contains { allowedValue in
                    Self.value(requestedValue, isGrantedBy: allowedValue)
                }
            }
        }
        if let requestedString = requested as? String,
            let allowedString = allowed as? String
        {
            return allowedString == requestedString
                || (allowedString.hasSuffix("*")
                    && requestedString.hasPrefix(String(allowedString.dropLast())))
        }
        if let requestedDictionary = requested as? [String: Any],
            let allowedDictionary = allowed as? [String: Any]
        {
            return requestedDictionary.allSatisfy { key, requestedValue in
                guard let allowedValue = allowedDictionary[key] else { return false }
                return Self.value(requestedValue, isGrantedBy: allowedValue)
            }
        }
        return (requested as AnyObject).isEqual(allowed)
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

    /// Whether an authenticated profile grants a concrete app-group identifier.
    public static func grantsAppGroup(_ group: String, in profile: ProvisioningProfile) -> Bool {
        guard profile.signatureVerified, !group.isEmpty, !group.contains("*"),
            let allowed = profile.entitlements["com.apple.security.application-groups"] as? [String]
        else { return false }
        return allowed.contains { Self.value(group, isGrantedBy: $0) }
    }

    /// The keys a profile grants, for the certificates UI.
    public static func grantedKeys(of profile: ProvisioningProfile) -> [String] {
        profile.entitlements.keys.sorted()
    }
}

extension EntitlementsPolicy.PolicyError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .profileDoesNotCover(let bundleIdentifier, let pattern):
            return "Profile App ID \(pattern) does not cover \(bundleIdentifier)."
        case .profileExpired(let expiration):
            return "The provisioning profile expired on \(expiration.formatted(date: .abbreviated, time: .omitted))."
        case .missingTeamIdentifier:
            return "The provisioning profile has no usable App ID prefix."
        case .unsupportedEntitlementValue:
            return "The requested entitlement contains a value that cannot be signed."
        case .entitlementNotGranted(let key):
            return "The provisioning profile does not authorize the requested value for entitlement \(key)."
        case .signedIdentityMismatch(let key):
            return "Signed entitlement \(key) does not match the selected profile identity."
        }
    }
}
