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
    }

    /// OID of the `signedData` content type.
    private static let signedDataOID = "1.2.840.113549.7.2"
    /// OID of the `data` content type inside `encapContentInfo`.
    private static let dataOID = "1.2.840.113549.1.7.1"

    /// Returns the plist bytes carried by a CMS SignedData document.
    public static func extractContent(_ data: Data) throws -> Data {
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
        guard type == signedDataOID else { throw CMSError.notSignedData }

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
            DERReader.oidString(contentType, in: data) == dataOID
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
    /// Profile name as Apple issued it, for example "iOS Team Provisioning
    /// Profile: AppName".
    public let name: String
    /// The profile UUID that installation records reference.
    public let uuid: String
    /// Team display name, when present.
    public let teamName: String?
    /// Team identifiers the profile is valid for.
    public let teamIdentifiers: [String]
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

    public enum ProfileError: Error, Equatable {
        case notAProfile(String)
        case missingField(String)
        case invalidSignature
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

    /// The seed (bundle prefix) part of the application identifier.
    public var applicationSeed: String? {
        guard let identifier = applicationIdentifier else { return nil }
        let parts = identifier.split(separator: ".", maxSplits: 1)
        return parts.first.map(String.init)
    }

    /// True when the profile grants the Apple team identifier entitlement.
    public var teamIdentifierFromEntitlements: String? {
        (entitlements["team-identifier"] as? String)
            ?? teamIdentifiers.first
    }

    /// True while the profile's expiration is in the future.
    public func isValid(now: Date = Date()) -> Bool {
        signatureVerified && expirationDate > now
            && (creationDate.map { $0 <= now } ?? true)
    }

    /// Whether this profile may sign `bundleIdentifier`.
    ///
    /// Wildcard profiles (`TEAMID.*`) cover everything under the team; exact
    /// profiles must match byte for byte.
    public func covers(bundleIdentifier: String) -> Bool {
        guard let identifier = applicationIdentifier else { return false }
        let prefix = (applicationSeed ?? "") + "."
        guard identifier.hasPrefix(prefix) else { return false }
        let pattern = String(identifier.dropFirst(prefix.count))
        if pattern == "*" { return true }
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
        guard let expiration = root["ExpirationDate"] as? Date else {
            throw ProfileError.missingField("ExpirationDate")
        }
        guard let entitlements = root["Entitlements"] as? [String: Any] else {
            throw ProfileError.missingField("Entitlements")
        }
        let entitlementsData = try PropertyListSerialization.data(
            fromPropertyList: entitlements, format: .binary, options: 0)

        return ProvisioningProfile(
            name: root["Name"] as? String ?? "Provisioning Profile",
            uuid: uuid,
            teamName: root["TeamName"] as? String,
            teamIdentifiers: root["TeamIdentifier"] as? [String] ?? [],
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

    /// Parses a profile from disk.
    public static func parse(contentsOf url: URL) throws -> ProvisioningProfile {
        try parse(Data(contentsOf: url))
    }
}
