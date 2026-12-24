//
//  ProvisioningProfile.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Extracts the payload plist from a CMS `SignedData` envelope.
///
/// Provisioning profiles (`.mobileprovision`) are CMS containers whose
/// encapsulated content is an Apple property list. KagiStore parses the
/// structure directly rather than searching for plist magic, so a profile
/// with unusual trailing data still decodes exactly once.
public enum CMSExtractor {
    public enum CMSError: Error, Equatable {
        case notContentInfo
        case notSignedData
        case noEncapsulatedContent
        case malformed(String)
        case tooLarge
    }

    /// Returns the plist bytes carried by a CMS SignedData document.
    public static func extractContent(_ data: Data) throws -> Data {
        guard data.count <= ProvisioningProfile.maximumImportSize else { throw CMSError.tooLarge }
        var outer = DERReader(data: data)
        guard let contentInfo = try outer.next(), contentInfo.isSequence else {
            throw CMSError.notContentInfo
        }
        var infoReader = outer.nested(contentInfo)
        var infoElements = try infoReader.all()
        guard infoElements.count >= 2, infoElements[0].isOID else {
            throw CMSError.notContentInfo
        }
        let type = DERReader.oidString(infoElements[0], in: data)
        guard type == CMSObjectIdentifier.signedData else { throw CMSError.notSignedData }

        // The content is [0] EXPLICIT wrapping SignedData.
        let explicit = infoElements[1]
        guard explicit.isContextSpecific else { throw CMSError.malformed("expected [0] content") }
        var signedReader = infoReader.nested(explicit)
        guard let signedData = try signedReader.next(), signedData.isSequence else {
            throw CMSError.notSignedData
        }

        // SignedData: version, digestAlgorithms, encapContentInfo, ...
        var signedNested = signedReader.nested(signedData)
        let signedElements = try signedNested.all()
        guard signedElements.count >= 3 else { throw CMSError.malformed("SignedData too short") }
        let encapInfo = signedElements[2]
        guard encapInfo.isSequence else { throw CMSError.malformed("encapContentInfo missing") }

        var encapReader = signedReader.nested(encapInfo)
        let encapElements = try encapReader.all()
        guard let contentType = encapElements.first, contentType.isOID,
            DERReader.oidString(contentType, in: data) == CMSObjectIdentifier.data
        else {
            throw CMSError.malformed("unsupported encapsulated content type")
        }
        guard encapElements.count >= 2, encapElements[1].isContextSpecific else {
            throw CMSError.noEncapsulatedContent
        }

        // [0] EXPLICIT OCTET STRING holding the plist.
        var contentReader = encapReader.nested(encapElements[1])
        guard let octets = try contentReader.next(), octets.isOctetString else {
            throw CMSError.malformed("expected OCTET STRING content")
        }
        return octets.content(in: data)
    }
}

/// A parsed provisioning profile.
public struct ProvisioningProfile: Sendable {
    /// Maximum serialized CMS envelope size accepted from user-controlled files.
    public static let maximumImportSize = 4 * 1_048_576

    /// Profile name as Apple issued it, for example "iOS Team Provisioning
    /// Profile: AppName".
    public let name: String
    /// The profile UUID that installation records reference.
    public let uuid: String
    /// Team display name, when present.
    public let teamName: String?
    /// Team identifiers the profile is valid for. These are distinct from
    /// App ID prefixes and must never be substituted for them.
    public let teamIdentifiers: [String]
    /// App ID prefixes that may appear before the dot in an application
    /// identifier. Legacy profiles may omit this root field; in that case
    /// the prefix is derived from the signed application-identifier value.
    public let applicationIdentifierPrefixes: [String]
    /// Human-readable App ID name.
    public let appName: String?
    public let creationDate: Date?
    public let expirationDate: Date
    /// Entitlements the profile grants, as a plist-serializable dictionary.
    public let entitlementsData: Data
    /// DER developer certificates authorized by the profile.
    public let developerCertificates: [Data]
    /// Device UDIDs the profile is provisioned for, absent for wildcard
    /// distribution profiles.
    public let provisionedDevices: [String]?
    /// True when the profile covers every device (enterprise-style).
    public let provisionsAllDevices: Bool
    /// The original `.mobileprovision` bytes, embedded verbatim when the
    /// package is signed.
    public let rawData: Data
    /// True only after the CMS signature and trusted signer chain passed.
    /// Plain plist payloads may be inspected, but cannot authorize signing.
    public let signatureVerified: Bool

    public enum ProfileError: LocalizedError, Equatable {
        case notAProfile(String)
        case missingField(String)
        case invalidSignature
        case tooLarge

        public var errorDescription: String? {
            switch self {
            case .notAProfile(let reason):
                return "The selected file is not a readable provisioning profile: \(reason). Choose a .mobileprovision file issued by Apple."
            case .missingField(let field):
                return "The provisioning profile is missing required field \(field). Re-download the profile from the developer account."
            case .invalidSignature:
                return "The provisioning profile CMS signature or trusted Apple certificate chain is invalid. It cannot authorize signing; obtain a verified profile from Apple."
            case .tooLarge:
                return "The provisioning profile exceeds the \(ProvisioningProfile.maximumImportSize)-byte import limit."
            }
        }
    }

    /// Entitlements as a dictionary.
    public var entitlements: [String: Any] {
        (try? PropertyListSerialization.propertyList(
            from: entitlementsData,
            options: [], format: nil)) as? [String: Any] ?? [:]
    }

    /// The profile's application-identifier entitlement, for example
    /// `TEAMID.com.example.app` or `TEAMID.*`.
    public var applicationIdentifier: String? {
        entitlements["application-identifier"] as? String
            ?? entitlements["com.apple.application-identifier"] as? String
    }

    /// The App ID prefix bound to `application-identifier`.
    ///
    /// Apple TeamIdentifier and ApplicationIdentifierPrefix are usually the
    /// same value, but legacy developer accounts can have different values.
    /// Preserve this accessor for callers that historically used
    /// `applicationSeed`; it always means App ID prefix, never signing team.
    public var applicationIdentifierPrefix: String? {
        guard let identifier = applicationIdentifier else { return nil }
        let candidates = applicationIdentifierPrefixes.isEmpty
            ? [String(identifier.prefix { $0 != "." })]
            : applicationIdentifierPrefixes
        return candidates.first { identifier.hasPrefix($0 + ".") }
    }

    public var applicationSeed: String? { applicationIdentifierPrefix }

    /// True when the profile grants the Apple team identifier entitlement.
    public var teamIdentifierFromEntitlements: String? {
        (entitlements["team-identifier"] as? String)
            ?? teamIdentifiers.first
    }

    /// Whether this profile's declared team metadata consistently authorizes
    /// one certificate team. App ID prefix is deliberately checked separately.
    public func matches(teamIdentifier: String) -> Bool {
        guard !teamIdentifier.isEmpty else { return false }
        let declaredTeams = Set(
            teamIdentifiers + [teamIdentifierFromEntitlements].compactMap { $0 })
        let entitlementTeam =
            entitlements["com.apple.developer.team-identifier"] as? String
        return declaredTeams.count == 1
            && declaredTeams.contains(teamIdentifier)
            && (entitlementTeam == nil || entitlementTeam == teamIdentifier)
    }

    /// True while the profile's expiration is in the future.
    public func isValid(now: Date = Date()) -> Bool {
        signatureVerified && expirationDate > now
            && (creationDate.map { $0 <= now } ?? true)
    }

    /// Whether this profile may sign `bundleIdentifier`.
    ///
    /// Exact App IDs and both full (`PREFIX.*`) and scoped
    /// (`PREFIX.com.example.*`) wildcard patterns are interpreted relative
    /// to the profile's App ID prefix—not its TeamIdentifier. The
    /// prefix-aware wildcard rule is adapted from `ProfileFitness.permits`
    /// in dylldev/wax-signer (Apache-2.0); attribution and license copy are
    /// recorded in the repository NOTICE and KagiStoreKit/Dependencies.
    public func covers(bundleIdentifier: String) -> Bool {
        guard let identifier = applicationIdentifier,
            let prefix = applicationIdentifierPrefix
        else { return false }
        let marker = prefix + "."
        guard identifier.hasPrefix(marker) else { return false }
        let pattern = String(identifier.dropFirst(marker.count))
        if pattern == "*" { return true }
        if pattern.hasSuffix(".*") {
            let scopedPrefix = String(pattern.dropLast(2))
            return bundleIdentifier.hasPrefix(scopedPrefix + ".")
        }
        return pattern == bundleIdentifier
    }

    /// Whether the profile authorizes installation on a specific device.
    /// Development/ad-hoc profiles with a device list require an exact UDID;
    /// enterprise profiles authorize all devices. Profiles that declare
    /// neither a device list nor all-device entitlement are not installable
    /// under this policy and fail closed.
    public func isEligible(forDeviceUDID udid: String?) -> Bool {
        if provisionsAllDevices { return true }
        guard let devices = provisionedDevices, !devices.isEmpty,
            let udid, !udid.isEmpty
        else { return false }
        return devices.contains {
            $0.caseInsensitiveCompare(udid) == .orderedSame
        }
    }

    /// Number of days until expiration, floored at zero.
    public func daysRemaining(now: Date = Date()) -> Int {
        ExpiryCalculator.daysRemaining(until: expirationDate, now: now)
    }

    // MARK: - Parsing

    /// Parses a `.mobileprovision` file.
    public static func parse(_ data: Data) throws -> ProvisioningProfile {
        guard data.count <= maximumImportSize else { throw ProfileError.tooLarge }
        var plistData: Data
        let signatureVerified: Bool
        do {
            plistData = try CMSExtractor.extractContent(data)
            do {
                try ProfileCMSVerifier.verify(data)
                signatureVerified = true
            } catch {
                throw ProfileError.invalidSignature
            }
        } catch let error as ProfileError {
            throw error
        } catch {
            // Plain plist profiles can be shown for diagnostics, but remain
            // explicitly untrusted and cannot pass isValid() for signing.
            plistData = data
            signatureVerified = false
        }

        guard
            let plist = try? PropertyListSerialization.propertyList(
                from: plistData,
                options: [],
                format: nil),
            let root = plist as? [String: Any]
        else {
            throw ProfileError.notAProfile("not a property list")
        }

        guard let uuid = root["UUID"] as? String else {
            throw ProfileError.missingField("UUID")
        }
        // UUID is later used in the on-disk profile filename. Validate its
        // syntax here so untrusted plist contents can never become a path.
        guard UUID(uuidString: uuid) != nil else {
            throw ProfileError.notAProfile("invalid UUID")
        }
        guard let expiration = root["ExpirationDate"] as? Date else {
            throw ProfileError.missingField("ExpirationDate")
        }
        guard let entitlements = root["Entitlements"] as? [String: Any] else {
            throw ProfileError.missingField("Entitlements")
        }
        guard let applicationIdentifier =
            (entitlements["application-identifier"] as? String)
                ?? (entitlements["com.apple.application-identifier"] as? String)
        else {
            throw ProfileError.missingField("Entitlements.application-identifier")
        }
        let actualPrefix = String(applicationIdentifier.prefix { $0 != "." })
        guard !actualPrefix.isEmpty,
            applicationIdentifier.count > actualPrefix.count + 1
        else {
            throw ProfileError.notAProfile("invalid application-identifier")
        }
        let applicationIdentifierPrefixes: [String]
        if let declaredPrefixes = root["ApplicationIdentifierPrefix"] {
            guard let prefixes = declaredPrefixes as? [String], !prefixes.isEmpty,
                prefixes.allSatisfy({ $0.range(of: "^[A-Z0-9]{10}$", options: .regularExpression) != nil }),
                Set(prefixes).count == prefixes.count,
                prefixes.contains(actualPrefix)
            else {
                throw ProfileError.notAProfile("invalid ApplicationIdentifierPrefix")
            }
            applicationIdentifierPrefixes = prefixes
        } else {
            // Legacy profiles sometimes omit this metadata. Deriving the
            // prefix from the signed app identifier is safe; substituting
            // TeamIdentifier is not.
            applicationIdentifierPrefixes = []
        }
        let entitlementsData = try PropertyListSerialization.data(
            fromPropertyList: entitlements, format: .binary, options: 0)

        return ProvisioningProfile(
            name: root["Name"] as? String ?? "Provisioning Profile",
            uuid: uuid,
            teamName: root["TeamName"] as? String,
            teamIdentifiers: root["TeamIdentifier"] as? [String] ?? [],
            applicationIdentifierPrefixes: applicationIdentifierPrefixes,
            appName: root["AppIDName"] as? String,
            creationDate: root["CreationDate"] as? Date,
            expirationDate: expiration,
            entitlementsData: entitlementsData,
            developerCertificates: root["DeveloperCertificates"] as? [Data] ?? [],
            provisionedDevices: root["ProvisionedDevices"] as? [String],
            provisionsAllDevices: root["ProvisionsAllDevices"] as? Bool ?? false,
            rawData: data,
            signatureVerified: signatureVerified
        )
    }

    /// Parses a bounded regular profile file without reading an unbounded
    /// attacker-controlled file into memory first.
    public static func parse(contentsOf url: URL) throws -> ProvisioningProfile {
        guard url.isFileURL,
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
            values.isRegularFile == true,
            values.isSymbolicLink != true
        else {
            throw ProfileError.notAProfile("the selected file is not a safe regular file")
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard let data = try handle.read(upToCount: maximumImportSize + 1),
            data.count <= maximumImportSize
        else {
            throw ProfileError.tooLarge
        }
        return try parse(data)
    }
}
