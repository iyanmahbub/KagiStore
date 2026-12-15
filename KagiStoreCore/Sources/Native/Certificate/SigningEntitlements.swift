// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation

/// Builds the profile-constrained entitlements blob passed to the signer.
///
/// A provisioning profile can contain wildcard identifiers, but an installed app's signed
/// `application-identifier` must be concrete. Custom values are retained only when the profile
/// authorizes them; a custom plist cannot add capabilities that the signing profile does not grant.
public enum SigningEntitlements {
    private struct CustomEntitlementContext {
        let authorized: [String: Any]
        let identity: (teamIdentifier: String, applicationIdentifier: String)
        let selectedAppGroups: [String]?
        let authorizedGroups: [String]
    }

    public enum ValidationError: LocalizedError, Equatable, Sendable {
        case invalidProfile
        case missingApplicationIdentifier
        case invalidBundleIdentifier
        case applicationIdentifierMismatch(pattern: String, bundleIdentifier: String)
        case invalidCustomEntitlements
        case unauthorizedEntitlement(String)
        case unauthorizedAppGroup(String)
        case missingOrInvalidExtensionProfile(bundleID: String)
        case certificateNotAuthorized
        case profileExpired
        case deviceNotProvisioned

        public var errorDescription: String? {
            switch self {
            case .invalidProfile:
                "The provisioning profile does not contain a valid Entitlements dictionary."
            case .missingApplicationIdentifier:
                "The provisioning profile does not contain an application identifier."
            case .invalidBundleIdentifier:
                "The application bundle identifier is not valid for signing."
            case .applicationIdentifierMismatch(let pattern, let bundleIdentifier):
                "The profile identifier \(pattern) does not authorize \(bundleIdentifier)."
            case .invalidCustomEntitlements:
                "Custom entitlements must be a valid property-list dictionary."
            case .unauthorizedEntitlement(let key):
                "The provisioning profile does not authorize the custom entitlement '\(key)'."
            case .unauthorizedAppGroup(let identifier):
                "The provisioning profile does not authorize the App Group '\(identifier)'."
            case .missingOrInvalidExtensionProfile(let bundleID):
                "Extension \(bundleID) requires its own valid provisioning profile."
            case .certificateNotAuthorized:
                "The signing certificate is not listed in the provisioning profile."
            case .profileExpired:
                "The extension provisioning profile has expired."
            case .deviceNotProvisioned:
                "The selected device is not listed in the extension provisioning profile."
            }
        }
    }

    public static func data(
        profileData: Data,
        customEntitlementsXML: String? = nil,
        bundleIdentifier: String,
        selectedAppGroups: [String]? = nil
    ) throws -> Data {
        try encodedPair(
            profileData: profileData,
            customEntitlementsXML: customEntitlementsXML,
            bundleIdentifier: bundleIdentifier,
            selectedAppGroups: selectedAppGroups
        ).xml
    }

    /// Resolves profile and user-selected entitlements once, then emits the XML and DER forms together.
    public static func encodedPair(
        profileData: Data,
        customEntitlementsXML: String? = nil,
        bundleIdentifier: String,
        selectedAppGroups: [String]? = nil
    ) throws -> DEREntitlementEncoder.EncodedPair {
        let profile = try MobileProvisionParser.propertyList(from: profileData)
        guard let authorized = profile["Entitlements"] as? [String: Any] else {
            throw ValidationError.invalidProfile
        }
        let identity = try resolveApplicationIdentifier(
            in: profile,
            authorizedEntitlements: authorized,
            bundleIdentifier: bundleIdentifier
        )
        var resolved = authorized
        resolved["application-identifier"] = identity.applicationIdentifier
        resolved["com.apple.developer.team-identifier"] = identity.teamIdentifier
        let authorizedGroups = try MobileProvisionParser.authorizedAppGroups(from: profileData)
        let effectiveGroups = try resolveSelectedAppGroups(selectedAppGroups, authorized: authorizedGroups)
        if selectedAppGroups != nil {
            if effectiveGroups.isEmpty {
                resolved.removeValue(forKey: "com.apple.security.application-groups")
            } else {
                resolved["com.apple.security.application-groups"] = effectiveGroups
            }
        }
        try mergeCustomEntitlements(
            customEntitlementsXML,
            into: &resolved,
            context: CustomEntitlementContext(
                authorized: authorized,
                identity: identity,
                selectedAppGroups: selectedAppGroups,
                authorizedGroups: authorizedGroups
            )
        )

        do {
            return try DEREntitlementEncoder.encodePair(resolved)
        } catch {
            throw ValidationError.invalidCustomEntitlements
        }
    }

    private static func resolveApplicationIdentifier(
        in profile: [String: Any],
        authorizedEntitlements: [String: Any],
        bundleIdentifier: String
    ) throws -> (teamIdentifier: String, applicationIdentifier: String) {
        guard let pattern = authorizedEntitlements["application-identifier"] as? String, !pattern.isEmpty else {
            throw ValidationError.missingApplicationIdentifier
        }
        guard isValidBundleIdentifier(bundleIdentifier) else {
            throw ValidationError.invalidBundleIdentifier
        }
        let teamIdentifier = (profile["TeamIdentifier"] as? [String])?.first
            ?? (authorizedEntitlements["com.apple.developer.team-identifier"] as? String)
            ?? pattern.split(separator: ".", maxSplits: 1).first.map(String.init)
        guard let teamIdentifier, !teamIdentifier.isEmpty else {
            throw ValidationError.missingApplicationIdentifier
        }

        let applicationIdentifier = "\(teamIdentifier).\(bundleIdentifier)"
        guard pattern.hasPrefix("\(teamIdentifier)."), matches(pattern, value: applicationIdentifier) else {
            throw ValidationError.applicationIdentifierMismatch(
                pattern: pattern,
                bundleIdentifier: bundleIdentifier
            )
        }
        return (teamIdentifier, applicationIdentifier)
    }

    private static func resolveSelectedAppGroups(
        _ selected: [String]?,
        authorized: [String]
    ) throws -> [String] {
        guard let selected else { return [] }
        var seen = Set<String>()
        var resolved: [String] = []
        for identifier in selected {
            guard MobileProvisionParser.isAppGroupIdentifierAuthorized(identifier, by: authorized) else {
                throw ValidationError.unauthorizedAppGroup(identifier)
            }
            if seen.insert(identifier).inserted { resolved.append(identifier) }
        }
        return resolved
    }

    private static func mergeCustomEntitlements(
        _ customEntitlementsXML: String?,
        into resolved: inout [String: Any],
        context: CustomEntitlementContext
    ) throws {
        guard let customEntitlementsXML,
              !customEntitlementsXML.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }
        let customData = Data(customEntitlementsXML.utf8)
        guard let custom = try? PropertyListSerialization.propertyList(
            from: customData,
            options: [],
            format: nil
        ) as? [String: Any] else {
            throw ValidationError.invalidCustomEntitlements
        }
        for (key, value) in custom {
            try mergeCustomEntitlement(key, value: value, into: &resolved, context: context)
        }
    }

    private static func mergeCustomEntitlement(
        _ key: String,
        value: Any,
        into resolved: inout [String: Any],
        context: CustomEntitlementContext
    ) throws {
        switch key {
        case "application-identifier":
            try mergeIdentityEntitlement(
                key,
                value: value,
                expected: context.identity.applicationIdentifier,
                into: &resolved
            )
        case "com.apple.developer.team-identifier":
            try mergeIdentityEntitlement(
                key,
                value: value,
                expected: context.identity.teamIdentifier,
                into: &resolved
            )
        case "com.apple.security.application-groups":
            try mergeAppGroups(value, key: key, into: &resolved, context: context)
        default:
            guard let allowedValue = context.authorized[key], isAuthorized(value, by: allowedValue) else {
                throw ValidationError.unauthorizedEntitlement(key)
            }
            resolved[key] = value
        }
    }

    private static func mergeIdentityEntitlement(
        _ key: String,
        value: Any,
        expected: String,
        into resolved: inout [String: Any]
    ) throws {
        guard (value as? String) == expected else {
            throw ValidationError.unauthorizedEntitlement(key)
        }
        resolved[key] = expected
    }

    private static func mergeAppGroups(
        _ value: Any,
        key: String,
        into resolved: inout [String: Any],
        context: CustomEntitlementContext
    ) throws {
        guard let requestedGroups = value as? [String] else {
            throw ValidationError.unauthorizedEntitlement(key)
        }
        for identifier in requestedGroups {
            let isAuthorized = MobileProvisionParser.isAppGroupIdentifierAuthorized(
                identifier,
                by: context.authorizedGroups
            )
            let isSelected = context.selectedAppGroups.map { $0.contains(identifier) } ?? true
            guard isAuthorized && isSelected else {
                throw ValidationError.unauthorizedAppGroup(identifier)
            }
        }
        guard context.selectedAppGroups == nil else { return }
        var seen = Set<String>()
        let unique = requestedGroups.filter { seen.insert($0).inserted }
        if unique.isEmpty {
            resolved.removeValue(forKey: key)
        } else {
            resolved[key] = unique
        }
    }

    static func validateProfile(
        _ profileData: Data,
        bundleIdentifier: String,
        deviceUDID: String?,
        evaluationDate: Date = .now
    ) throws {
        _ = try data(profileData: profileData, bundleIdentifier: bundleIdentifier)
        let profile = try MobileProvisionParser.propertyList(from: profileData)
        guard let expirationDate = profile["ExpirationDate"] as? Date else {
            throw ValidationError.invalidProfile
        }
        if expirationDate <= evaluationDate {
            throw ValidationError.profileExpired
        }
        if let deviceUDID,
           !UDIDMatcher().evaluate(propertyList: profile, deviceUDID: deviceUDID).isDeviceIncluded {
            throw ValidationError.deviceNotProvisioned
        }
    }

    static func validateCertificate(_ certificate: Data, against profileData: Data) throws {
        let profile = try MobileProvisionParser.propertyList(from: profileData)
        guard let allowedCertificates = profile["DeveloperCertificates"] as? [Data],
              !allowedCertificates.isEmpty,
              allowedCertificates.contains(certificate) else {
            throw ValidationError.certificateNotAuthorized
        }
    }

    private static func isValidBundleIdentifier(_ bundleIdentifier: String) -> Bool {
        let components = bundleIdentifier.split(separator: ".", omittingEmptySubsequences: false)
        guard components.count >= 2 else { return false }
        return components.allSatisfy { component in
            !component.isEmpty
                && component.first != "-"
                && component.last != "-"
                && component.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        }
    }

    private static func matches(_ pattern: String, value: String) -> Bool {
        guard let wildcard = pattern.firstIndex(of: "*") else { return pattern == value }
        guard pattern[pattern.index(after: wildcard)...].isEmpty else { return false }
        return value.hasPrefix(String(pattern[..<wildcard]))
    }

    static func isAuthorized(_ requested: Any, by allowed: Any) -> Bool {
        if let requestedString = requested as? String, let allowedString = allowed as? String {
            return matches(allowedString, value: requestedString)
        }
        if let requestedBool = requested as? Bool, let allowedBool = allowed as? Bool {
            return requestedBool == allowedBool || (!requestedBool && allowedBool)
        }
        if let requestedValues = requested as? [Any], let allowedValues = allowed as? [Any] {
            return requestedValues.allSatisfy { requestedValue in
                allowedValues.contains { isAuthorized(requestedValue, by: $0) }
            }
        }
        if let requestedDictionary = requested as? [String: Any],
           let allowedDictionary = allowed as? [String: Any] {
            return requestedDictionary.allSatisfy { key, value in
                guard let allowedValue = allowedDictionary[key] else { return false }
                return isAuthorized(value, by: allowedValue)
            }
        }
        if let requestedData = requested as? Data, let allowedData = allowed as? Data {
            return requestedData == allowedData
        }
        return (requested as? NSObject)?.isEqual(allowed) ?? false
    }
}
