//
//  PlistDiff.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import CoreFoundation
import Foundation

/// Compares plist entries against a reference set, such as what a
/// provisioning profile grants or an app's untouched Info.plist.
public enum PlistDiff {
    public enum Match: Equatable {
        case matches
        case missing
        case differs
        /// The entitlement uses a wildcard or value shape this advisory
        /// comparator intentionally does not interpret.
        case unsupported
    }

    /// Compare one signed entitlement against a profile grant. Arrays and
    /// dictionaries are subset grants; a terminal `*` is a prefix grant.
    /// Associated-domain patterns are deliberately not interpreted as generic
    /// string prefixes. Application-ID coverage remains a separate,
    /// prefix-aware ProvisioningProfile check.
    public static func match(
        key: String, value: Any,
        against reference: [String: Any],
        applicationIdentifierPrefix: String? = nil
    ) -> Match {
        if let number = value as? NSNumber,
            CFGetTypeID(number) == CFBooleanGetTypeID(), !number.boolValue
        {
            return .matches
        }
        guard let referenceValue = reference[key] else { return .missing }
        let candidate = key == "keychain-access-groups"
            ? normalizeKeychainGroups(value, prefix: applicationIdentifierPrefix)
            : value
        let grant = key == "keychain-access-groups"
            ? normalizeKeychainGroups(referenceValue, prefix: applicationIdentifierPrefix)
            : referenceValue
        switch compare(
            candidate, grant,
            allowWildcard: key != "com.apple.developer.associated-domains")
        {
        case .matches: return .matches
        case .differs: return .differs
        case .unsupported: return .unsupported
        }
    }

    /// Count of entries that don't cleanly match; a nil reference
    /// (nothing selected) flags nothing.
    public static func flaggedCount(
        in dict: [String: Any],
        against reference: [String: Any]?
    ) -> Int {
        guard let reference else { return 0 }
        return dict.reduce(into: 0) { count, entry in
            if match(
                key: entry.key, value: entry.value,
                against: reference) != .matches
            {
                count += 1
            }
        }
    }

    private enum ValueMatch {
        case matches
        case differs
        case unsupported
    }

    private static func compare(
        _ requested: Any,
        _ granted: Any,
        allowWildcard: Bool
    ) -> ValueMatch {
        if (requested as? NSObject)?.isEqual(granted as? NSObject) == true {
            return .matches
        }
        if let number = requested as? NSNumber,
            CFGetTypeID(number) == CFBooleanGetTypeID(), !number.boolValue
        {
            return .matches
        }
        if let requestedString = requested as? String,
            let grantedString = granted as? String
        {
            guard requestedString.contains("*") || grantedString.contains("*") else {
                return .differs
            }
            guard allowWildcard else { return .unsupported }
            let wildcardCount = grantedString.filter { $0 == "*" }.count
            guard wildcardCount == 1, grantedString.hasSuffix("*") else {
                return .unsupported
            }
            let prefix = String(grantedString.dropLast())
            return requestedString.hasPrefix(prefix) ? .matches : .differs
        }
        if let requestedArray = requested as? [Any],
            let grantedArray = granted as? [Any]
        {
            for requestedValue in requestedArray {
                let matches = grantedArray.map {
                    compare(requestedValue, $0, allowWildcard: allowWildcard)
                }
                if matches.contains(where: { if case .matches = $0 { return true }; return false }) {
                    continue
                }
                if matches.contains(where: { if case .unsupported = $0 { return true }; return false }) {
                    return .unsupported
                }
                return .differs
            }
            return .matches
        }
        if let requestedDictionary = requested as? [String: Any],
            let grantedDictionary = granted as? [String: Any]
        {
            for (key, requestedValue) in requestedDictionary {
                guard let grantedValue = grantedDictionary[key] else { return .differs }
                switch compare(requestedValue, grantedValue, allowWildcard: allowWildcard) {
                case .matches: continue
                case .differs: return .differs
                case .unsupported: return .unsupported
                }
            }
            return .matches
        }
        if containsWildcard(requested) || containsWildcard(granted) {
            return .unsupported
        }
        return .differs
    }

    private static func containsWildcard(_ value: Any) -> Bool {
        if let string = value as? String { return string.contains("*") }
        if let array = value as? [Any] { return array.contains(where: containsWildcard) }
        if let dictionary = value as? [String: Any] {
            return dictionary.values.contains(where: containsWildcard)
        }
        return false
    }

    /// Rebind legacy/team-prefixed keychain groups to the profile App ID
    /// prefix before applying exact/prefix-grant comparison.
    private static func normalizeKeychainGroups(_ value: Any, prefix: String?) -> Any {
        guard let prefix, !prefix.isEmpty, let groups = value as? [String] else { return value }
        return groups.map { group in
            if group.hasPrefix(prefix + ".") { return group }
            if let range = group.range(of: "^[A-Z0-9]{10}\\.", options: .regularExpression) {
                return prefix + "." + group[range.upperBound...]
            }
            return prefix + "." + group
        }
    }
}
