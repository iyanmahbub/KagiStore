// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Extracts the property list embedded in a provisioning profile without validating its signature.
public enum MobileProvisionParser {
    public enum ParseError: LocalizedError {
        case missingPropertyList
        case invalidPropertyList

        public var errorDescription: String? {
            switch self {
            case .missingPropertyList: "The provisioning profile does not contain an XML property list."
            case .invalidPropertyList: "The provisioning profile contains an invalid property list."
            }
        }

        public var recoverySuggestion: String? {
            "Import a valid provisioning profile downloaded from your developer account."
        }
    }

    public static func propertyList(from data: Data) throws -> [String: Any] {
        let xmlDeclaration = Data("<?xml".utf8)
        let plistOpening = Data("<plist".utf8)
        let plistClosing = Data("</plist>".utf8)

        guard let opening = data.range(of: plistOpening),
              let closing = data.range(of: plistClosing, in: opening.lowerBound..<data.endIndex) else {
            throw ParseError.missingPropertyList
        }

        let prefix = data.startIndex..<opening.lowerBound
        let start = data.range(of: xmlDeclaration, options: .backwards, in: prefix)?.lowerBound ?? opening.lowerBound
        let xml = data.subdata(in: start..<closing.upperBound)
        guard let value = try? PropertyListSerialization.propertyList(from: xml, options: [], format: nil),
              let dictionary = value as? [String: Any] else {
            throw ParseError.invalidPropertyList
        }
        return dictionary
    }

    /// Returns the concrete bundle identifier from an explicit App ID profile entitlement.
    /// Wildcard profiles intentionally return nil so the app's source identifier remains the default.
    public static func explicitBundleIdentifier(from profileData: Data) throws -> String? {
        let profile = try propertyList(from: profileData)
        let entitlements = profile["Entitlements"] as? [String: Any] ?? [:]
        guard let applicationIdentifier = entitlements["application-identifier"] as? String,
              !applicationIdentifier.isEmpty,
              !applicationIdentifier.hasSuffix(".*"),
              let separator = applicationIdentifier.firstIndex(of: ".") else {
            return nil
        }
        let bundleIdentifier = String(applicationIdentifier[applicationIdentifier.index(after: separator)...])
        guard !bundleIdentifier.isEmpty,
              !bundleIdentifier.contains("*"),
              bundleIdentifier.split(separator: ".").allSatisfy({ !$0.isEmpty }) else {
            return nil
        }
        return bundleIdentifier
    }

    /// Matches an imported PKCS#12 leaf certificate to the profile's DeveloperCertificates array.
    public static func authorizesDeveloperCertificate(_ certificateDER: Data, in profile: [String: Any]) -> Bool {
        guard !certificateDER.isEmpty,
              let certificates = profile["DeveloperCertificates"] as? [Data] else { return false }
        return certificates.contains(certificateDER)
    }

    /// App Group identifiers granted by the profile, suitable for the signing UI.
    public static func authorizedAppGroups(from profileData: Data) throws -> [String] {
        let profile = try propertyList(from: profileData)
        let entitlements = profile["Entitlements"] as? [String: Any] ?? [:]
        let groups = entitlements["com.apple.security.application-groups"] as? [String] ?? []
        var seen = Set<String>()
        return groups.filter { isValidAppGroupPattern($0) && seen.insert($0).inserted }
    }

    /// Validates a concrete `group.*` identifier before it can be selected or added.
    public static func isValidAppGroupIdentifier(_ identifier: String) -> Bool {
        isValidAppGroup(identifier, allowWildcard: false)
    }

    /// Confirms a concrete App Group is explicitly authorized or covered by a profile wildcard.
    public static func isAppGroupIdentifierAuthorized(
        _ identifier: String,
        by authorizedPatterns: [String]
    ) -> Bool {
        guard isValidAppGroupIdentifier(identifier) else { return false }
        return authorizedPatterns.contains { pattern in
            guard isValidAppGroupPattern(pattern) else { return false }
            guard pattern.hasSuffix(".*") else { return pattern == identifier }
            let prefix = String(pattern.dropLast())
            return identifier.hasPrefix(prefix)
        }
    }

    private static func isValidAppGroupPattern(_ value: String) -> Bool {
        isValidAppGroup(value, allowWildcard: true)
    }

    private static func isValidAppGroup(_ value: String, allowWildcard: Bool) -> Bool {
        guard value.hasPrefix("group."),
              value.count > "group.".count,
              value.count <= 255,
              !value.hasSuffix("."),
              !value.contains("..") else {
            return false
        }
        let wildcardIsValid = allowWildcard && value.hasSuffix(".*") && value.filter { $0 == "*" }.count == 1
        let identifier = wildcardIsValid ? String(value.dropLast()) : value
        guard !identifier.contains("*") else { return false }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-_")
        return identifier.unicodeScalars.allSatisfy { allowed.contains($0) }
    }
}
