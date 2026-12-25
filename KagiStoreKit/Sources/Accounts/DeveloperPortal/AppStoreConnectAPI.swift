//
//  AppStoreConnectAPI.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import CryptoKit
import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// A user-created App Store Connect Team API key for the supported public API.
/// The .p8 private key is kept in memory only while a request is being signed
/// and is redacted from textual representations.
public struct AppStoreConnectAPIKey: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let issuerID: String
    public let keyID: String
    fileprivate let privateKeyPEM: String

    public init(issuerID: String, keyID: String, privateKeyPEM: String) throws {
        let issuer = issuerID.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = keyID.trimmingCharacters(in: .whitespacesAndNewlines)
        let pem = privateKeyPEM.trimmingCharacters(in: .whitespacesAndNewlines)
        let beginMarker = ["-----BEGIN ", "PRIVATE KEY-----"].joined()
        let endMarker = ["-----END ", "PRIVATE KEY-----"].joined()
        guard UUID(uuidString: issuer) != nil,
            key.utf8.count == 10,
            key.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) }),
            pem.utf8.count <= 32 * 1_024,
            pem.contains(beginMarker),
            pem.contains(endMarker)
        else {
            throw AppStoreConnectAPIError.invalidCredentials
        }
        do {
            _ = try P256.Signing.PrivateKey(pemRepresentation: pem)
        } catch {
            throw AppStoreConnectAPIError.invalidCredentials
        }
        self.issuerID = issuer
        self.keyID = key
        self.privateKeyPEM = pem
    }

    public var description: String { "AppStoreConnectAPIKey([redacted])" }
    public var debugDescription: String { description }

    /// Creates a short-lived ES256 bearer token. App Store Connect rejects
    /// tokens with lifetimes over 20 minutes; this client uses five minutes.
    func bearerToken(now: Date = .now) throws -> String {
        let issuedAt = Int64(now.timeIntervalSince1970)
        guard issuedAt > 0 else { throw AppStoreConnectAPIError.invalidCredentials }
        let header: [String: String] = ["alg": "ES256", "kid": keyID, "typ": "JWT"]
        let claims: [String: Any] = [
            "aud": "appstoreconnect-v1",
            "exp": issuedAt + 300,
            "iat": issuedAt,
            "iss": issuerID,
        ]
        let encodedHeader = try Self.base64URL(JSONSerialization.data(withJSONObject: header, options: [.sortedKeys]))
        let encodedClaims = try Self.base64URL(JSONSerialization.data(withJSONObject: claims, options: [.sortedKeys]))
        let signingInput = "\(encodedHeader).\(encodedClaims)"
        let key: P256.Signing.PrivateKey
        do {
            key = try P256.Signing.PrivateKey(pemRepresentation: privateKeyPEM)
        } catch {
            throw AppStoreConnectAPIError.invalidCredentials
        }
        let signature: P256.Signing.ECDSASignature
        do {
            signature = try key.signature(for: Data(signingInput.utf8))
        } catch {
            throw AppStoreConnectAPIError.tokenCreationFailed
        }
        return "\(signingInput).\(Self.base64URL(signature.rawRepresentation))"
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// Minimal supported App Store Connect Devices API representation.
public struct AppStoreConnectDevice: Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let udid: String
    public let platform: String
    public let status: String?

    public init(id: String, name: String, udid: String, platform: String, status: String? = nil) {
        self.id = id
        self.name = name
        self.udid = udid
        self.platform = platform
        self.status = status
    }
}

/// A registered App ID resource. `resourceID` is Apple's opaque JSON:API
/// identifier; `identifier` is the reverse-DNS bundle identifier used by apps.
public struct AppStoreConnectBundleID: Sendable, Equatable, Identifiable {
    public let resourceID: String
    public let identifier: String
    public let name: String
    public let platform: String

    public var id: String { resourceID }

    public init(resourceID: String, identifier: String, name: String, platform: String) {
        self.resourceID = resourceID
        self.identifier = identifier
        self.name = name
        self.platform = platform
    }
}

/// App Store Connect currently supports enabling the capability, but does not
/// expose the separate App Group identifier creation/assignment operations.
public struct AppStoreConnectBundleIDCapability: Sendable, Equatable, Identifiable {
    public let resourceID: String
    public let capabilityType: String
    public let settings: [[String: String]]

    public var id: String { resourceID }

    public init(resourceID: String, capabilityType: String, settings: [[String: String]] = []) {
        self.resourceID = resourceID
        self.capabilityType = capabilityType
        self.settings = settings
    }
}

/// A signing certificate resource in the developer account.
///
/// Deliberately excludes `certificateContent`: listing supports inventory
/// and certificate-slot diagnostics, and KagiStore does not retain PEM
/// material returned by a list call. `isActivated` is `nil` when Apple omits
/// the `activated` attribute.
public struct AppStoreConnectCertificate: Sendable, Equatable, Identifiable {
    public let resourceID: String
    public let certificateType: String
    public let displayName: String?
    public let name: String?
    public let serialNumber: String?
    public let platform: String?
    public let expirationDate: Date?
    public let isActivated: Bool?

    public var id: String { resourceID }

    public init(
        resourceID: String, certificateType: String, displayName: String? = nil,
        name: String? = nil, serialNumber: String? = nil, platform: String? = nil,
        expirationDate: Date? = nil, isActivated: Bool? = nil
    ) {
        self.resourceID = resourceID
        self.certificateType = certificateType
        self.displayName = displayName
        self.name = name
        self.serialNumber = serialNumber
        self.platform = platform
        self.expirationDate = expirationDate
        self.isActivated = isActivated
    }
}

/// A provisioning profile resource in the developer account.
///
/// Deliberately excludes `profileContent`: listing supports inventory only.
/// Downloading and installing a profile remains a separate, explicit
/// operation; this summary never treats a listed profile as authorized for
/// signing. `bundleIDResourceID` is `nil` when Apple omits the linkage.
public struct AppStoreConnectProfile: Sendable, Equatable, Identifiable {
    public let resourceID: String
    public let name: String
    public let uuid: String?
    public let profileType: String?
    public let profileState: String?
    public let platform: String?
    public let expirationDate: Date?
    public let createdDate: Date?
    public let bundleIDResourceID: String?

    public var id: String { resourceID }

    public init(
        resourceID: String, name: String, uuid: String? = nil,
        profileType: String? = nil, profileState: String? = nil,
        platform: String? = nil, expirationDate: Date? = nil,
        createdDate: Date? = nil, bundleIDResourceID: String? = nil
    ) {
        self.resourceID = resourceID
        self.name = name
        self.uuid = uuid
        self.profileType = profileType
        self.profileState = profileState
        self.platform = platform
        self.expirationDate = expirationDate
        self.createdDate = createdDate
        self.bundleIDResourceID = bundleIDResourceID
    }
}

public enum AppStoreConnectAPIError: Error, LocalizedError, Equatable {
    case invalidCredentials
    case tokenCreationFailed
    case invalidDevice
    case invalidBundleIdentifier
    case invalidCertificateType
    case invalidProfileType
    case invalidResourceIdentifier
    case malformedResponse
    case httpStatus(Int)

    public var errorDescription: String? {
        switch self {
        case .invalidCredentials:
            "The App Store Connect API key is invalid. Check the Issuer ID, Key ID, and downloaded .p8 file."
        case .tokenCreationFailed:
            "A short-lived App Store Connect authorization token could not be created."
        case .invalidDevice:
            "The device name or UDID is invalid."
        case .invalidBundleIdentifier:
            "The bundle identifier or App ID name is invalid. Use a concrete reverse-DNS identifier and a non-empty name."
        case .invalidCertificateType:
            "The certificate type filter is not a documented App Store Connect certificate type."
        case .invalidProfileType:
            "The profile type filter is not a documented App Store Connect profile type."
        case .invalidResourceIdentifier:
            "App Store Connect returned an invalid resource identifier."
        case .malformedResponse:
            "App Store Connect returned an unreadable response."
        case .httpStatus(let status):
            "App Store Connect returned HTTP \(status). Verify the API key role and team permissions."
        }
    }
}

/// Client for Apple's documented App Store Connect API. Its base host is
/// fixed; credentials are never sent to a URL supplied by a caller.
public struct AppStoreConnectAPI: Sendable {
    private static let baseURL = URL(string: "https://api.appstoreconnect.apple.com")!

    /// Documented `CertificateType` values accepted as a list filter.
    private static let certificateTypeValues: Set<String> = [
        "APPLE_PAY", "APPLE_PAY_MERCHANT_IDENTITY", "APPLE_PAY_PSP_IDENTITY",
        "APPLE_PAY_RSA", "DEVELOPER_ID_KEXT", "DEVELOPER_ID_KEXT_G2",
        "DEVELOPER_ID_APPLICATION", "DEVELOPER_ID_APPLICATION_G2",
        "DEVELOPMENT", "DISTRIBUTION", "IDENTITY_ACCESS", "IOS_DEVELOPMENT",
        "IOS_DISTRIBUTION", "MAC_APP_DISTRIBUTION", "MAC_INSTALLER_DISTRIBUTION",
        "MAC_APP_DEVELOPMENT", "PASS_TYPE_ID", "PASS_TYPE_ID_WITH_NFC",
    ]

    /// Documented profile-type values accepted as a list filter.
    private static let profileTypeValues: Set<String> = [
        "IOS_APP_DEVELOPMENT", "IOS_APP_STORE", "IOS_APP_ADHOC",
        "IOS_APP_INHOUSE", "MAC_APP_DEVELOPMENT", "MAC_APP_STORE",
        "MAC_APP_DIRECT", "TVOS_APP_DEVELOPMENT", "TVOS_APP_STORE",
        "TVOS_APP_ADHOC", "TVOS_APP_INHOUSE", "MAC_CATALYST_APP_DEVELOPMENT",
        "MAC_CATALYST_APP_STORE", "MAC_CATALYST_APP_DIRECT",
    ]
    private let apiKey: AppStoreConnectAPIKey
    private let http: HTTPClient

    public init(apiKey: AppStoreConnectAPIKey, http: HTTPClient = URLSessionHTTPClient()) {
        self.apiKey = apiKey
        self.http = http
    }

    /// Validates the key and its Certificates, Identifiers & Profiles access.
    /// A successful response only confirms the API call; it does not claim an
    /// Apple ID/GrandSlam session or a device connection.
    public func validateCredentials() async throws {
        _ = try await request(path: "/v1/devices", query: [("limit", "1")], method: "GET")
    }

    /// Lists at most 200 devices, optionally filtering by exact UDID.
    public func devices(matchingUDID udid: String? = nil, limit: Int = 200) async throws -> [AppStoreConnectDevice] {
        let boundedLimit = min(max(limit, 1), 200)
        var query = [("limit", String(boundedLimit))]
        if let udid {
            guard Self.isSafeDeviceIdentifier(udid) else { throw AppStoreConnectAPIError.invalidDevice }
            query.append(("filter[udid]", udid))
        }
        let data = try await request(path: "/v1/devices", query: query, method: "GET")
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let items = root["data"] as? [[String: Any]]
        else { throw AppStoreConnectAPIError.malformedResponse }
        return items.compactMap { item in
            guard let id = item["id"] as? String,
                let attributes = item["attributes"] as? [String: Any],
                let name = attributes["name"] as? String,
                let deviceUDID = attributes["udid"] as? String,
                let platform = attributes["platform"] as? String
            else { return nil }
            return AppStoreConnectDevice(
                id: id, name: name, udid: deviceUDID,
                platform: platform, status: attributes["status"] as? String)
        }
    }

    /// Registers a development device through Apple's documented endpoint.
    /// Existing exact UDID matches are returned instead of consuming another
    /// device slot. HTTP conflicts are rechecked before being surfaced.
    @discardableResult
    public func registerDevice(udid: String, name: String) async throws -> AppStoreConnectDevice {
        let normalizedUDID = udid.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let normalizedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isSafeDeviceIdentifier(normalizedUDID),
            !normalizedName.isEmpty, normalizedName.utf8.count <= 255,
            !normalizedName.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else { throw AppStoreConnectAPIError.invalidDevice }
        if let existing = try await devices(matchingUDID: normalizedUDID, limit: 1).first {
            return existing
        }
        let body: [String: Any] = [
            "data": [
                "type": "devices",
                "attributes": ["name": normalizedName, "platform": "IOS", "udid": normalizedUDID],
            ]
        ]
        do {
            let data = try await request(
                path: "/v1/devices", query: [], method: "POST",
                body: try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys]))
            guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                let item = root["data"] as? [String: Any],
                let id = item["id"] as? String,
                let attributes = item["attributes"] as? [String: Any],
                let returnedUDID = attributes["udid"] as? String,
                returnedUDID.caseInsensitiveCompare(normalizedUDID) == .orderedSame
            else { throw AppStoreConnectAPIError.malformedResponse }
            return AppStoreConnectDevice(
                id: id,
                name: (attributes["name"] as? String) ?? normalizedName,
                udid: returnedUDID,
                platform: (attributes["platform"] as? String) ?? "IOS",
                status: attributes["status"] as? String)
        } catch AppStoreConnectAPIError.httpStatus(409) {
            if let existing = try await devices(matchingUDID: normalizedUDID, limit: 1).first {
                return existing
            }
            throw AppStoreConnectAPIError.httpStatus(409)
        }
    }

    /// Lists bundle identifiers using Apple's exact-identifier filter. The
    /// server-side filter avoids treating a page-limited unfiltered response
    /// as a complete team inventory.
    public func bundleIdentifiers(matching identifier: String, limit: Int = 50) async throws -> [AppStoreConnectBundleID] {
        guard Self.isSafeBundleIdentifier(identifier) else {
            throw AppStoreConnectAPIError.invalidBundleIdentifier
        }
        let boundedLimit = min(max(limit, 1), 200)
        let data = try await request(
            path: "/v1/bundleIds",
            query: [("filter[identifier]", identifier), ("limit", String(boundedLimit))],
            method: "GET")
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let items = root["data"] as? [[String: Any]]
        else { throw AppStoreConnectAPIError.malformedResponse }
        return items.compactMap(Self.decodeBundleIdentifier)
            .filter { $0.identifier.caseInsensitiveCompare(identifier) == .orderedSame }
    }

    /// Registers a concrete iOS App ID. Existing exact identifiers are
    /// returned idempotently; a 409 is re-read to handle concurrent creation.
    @discardableResult
    public func registerBundleIdentifier(identifier: String, name: String) async throws -> AppStoreConnectBundleID {
        let normalizedIdentifier = identifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normalizedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isSafeBundleIdentifier(normalizedIdentifier),
            !normalizedName.isEmpty, normalizedName.utf8.count <= 255,
            !normalizedName.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else { throw AppStoreConnectAPIError.invalidBundleIdentifier }
        if let existing = try await bundleIdentifiers(matching: normalizedIdentifier, limit: 50).first {
            return existing
        }
        let body: [String: Any] = [
            "data": [
                "type": "bundleIds",
                "attributes": [
                    "identifier": normalizedIdentifier,
                    "name": normalizedName,
                    "platform": "IOS",
                ],
            ]
        ]
        do {
            let data = try await request(
                path: "/v1/bundleIds", query: [], method: "POST",
                body: try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys]))
            guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                let item = root["data"] as? [String: Any],
                let result = Self.decodeBundleIdentifier(item),
                result.identifier.caseInsensitiveCompare(normalizedIdentifier) == .orderedSame
            else { throw AppStoreConnectAPIError.malformedResponse }
            return result
        } catch AppStoreConnectAPIError.httpStatus(409) {
            if let existing = try await bundleIdentifiers(matching: normalizedIdentifier, limit: 50).first {
                return existing
            }
            throw AppStoreConnectAPIError.httpStatus(409)
        }
    }

    /// Enables the App Groups capability on an existing App ID. This does not
    /// create or assign an App Group identifier; Apple's public API does not
    /// expose those separate Developer Portal operations.
    @discardableResult
    public func enableAppGroupsCapability(bundleIDResourceID: String) async throws -> AppStoreConnectBundleIDCapability {
        guard Self.isSafeResourceIdentifier(bundleIDResourceID) else {
            throw AppStoreConnectAPIError.invalidResourceIdentifier
        }
        let existing = try await bundleIDCapabilities(bundleIDResourceID: bundleIDResourceID)
        if let capability = existing.first(where: { $0.capabilityType == "APP_GROUPS" }) {
            return capability
        }
        let body: [String: Any] = [
            "data": [
                "type": "bundleIdCapabilities",
                "attributes": ["capabilityType": "APP_GROUPS"],
                "relationships": [
                    "bundleId": ["data": ["type": "bundleIds", "id": bundleIDResourceID]]
                ],
            ]
        ]
        do {
            let data = try await request(
                path: "/v1/bundleIdCapabilities", query: [], method: "POST",
                body: try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys]))
            guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                let item = root["data"] as? [String: Any],
                let capability = Self.decodeCapability(item), capability.capabilityType == "APP_GROUPS"
            else { throw AppStoreConnectAPIError.malformedResponse }
            return capability
        } catch AppStoreConnectAPIError.httpStatus(409) {
            if let capability = try await bundleIDCapabilities(bundleIDResourceID: bundleIDResourceID)
                .first(where: { $0.capabilityType == "APP_GROUPS" })
            {
                return capability
            }
            throw AppStoreConnectAPIError.httpStatus(409)
        }
    }

    public func bundleIDCapabilities(bundleIDResourceID: String) async throws -> [AppStoreConnectBundleIDCapability] {
        guard Self.isSafeResourceIdentifier(bundleIDResourceID) else {
            throw AppStoreConnectAPIError.invalidResourceIdentifier
        }
        let data = try await request(
            path: "/v1/bundleIds/\(bundleIDResourceID)/bundleIdCapabilities",
            query: [("limit", "200")], method: "GET")
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let items = root["data"] as? [[String: Any]]
        else { throw AppStoreConnectAPIError.malformedResponse }
        return items.compactMap(Self.decodeCapability)
    }

    /// Lists at most 200 signing certificates, optionally filtered by exact
    /// documented certificate type. The sparse field selection excludes
    /// `certificateContent`, so certificate PEM material is never requested
    /// or retained by this inventory call.
    public func certificates(
        certificateType: String? = nil, limit: Int = 200
    ) async throws -> [AppStoreConnectCertificate] {
        let boundedLimit = min(max(limit, 1), 200)
        var query = [
            ("limit", String(boundedLimit)),
            (
                "fields[certificates]",
                "certificateType,displayName,name,serialNumber,platform,expirationDate,activated"
            ),
        ]
        if let certificateType {
            guard Self.certificateTypeValues.contains(certificateType) else {
                throw AppStoreConnectAPIError.invalidCertificateType
            }
            query.append(("filter[certificateType]", certificateType))
        }
        let data = try await request(path: "/v1/certificates", query: query, method: "GET")
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let items = root["data"] as? [[String: Any]]
        else { throw AppStoreConnectAPIError.malformedResponse }
        return items.compactMap(Self.decodeCertificate)
    }

    /// Lists iOS development certificates. This is the inventory behind the
    /// free-account certificate-slot diagnostic; it only filters Apple's
    /// list and does not claim how many slots remain.
    public func developmentCertificates(
        limit: Int = 200
    ) async throws -> [AppStoreConnectCertificate] {
        try await certificates(certificateType: "IOS_DEVELOPMENT", limit: limit)
    }

    /// Lists at most 200 provisioning profiles, optionally filtered by exact
    /// documented profile type. The sparse field selection excludes
    /// `profileContent`, so profile payloads are never requested or retained
    /// by this inventory call, and a listed profile is not treated as
    /// authorized for signing.
    public func profiles(
        profileType: String? = nil, limit: Int = 200
    ) async throws -> [AppStoreConnectProfile] {
        let boundedLimit = min(max(limit, 1), 200)
        var query = [
            ("limit", String(boundedLimit)),
            (
                "fields[profiles]",
                "name,platform,uuid,createdDate,profileState,profileType,expirationDate"
            ),
        ]
        if let profileType {
            guard Self.profileTypeValues.contains(profileType) else {
                throw AppStoreConnectAPIError.invalidProfileType
            }
            query.append(("filter[profileType]", profileType))
        }
        let data = try await request(path: "/v1/profiles", query: query, method: "GET")
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let items = root["data"] as? [[String: Any]]
        else { throw AppStoreConnectAPIError.malformedResponse }
        return items.compactMap(Self.decodeProfile)
    }

    private static func decodeCertificate(
        _ item: [String: Any]
    ) -> AppStoreConnectCertificate? {
        guard item["type"] as? String == "certificates",
            let id = item["id"] as? String, isSafeResourceIdentifier(id),
            let attributes = item["attributes"] as? [String: Any],
            let certificateType = boundedToken(attributes["certificateType"] as? String)
        else { return nil }
        return AppStoreConnectCertificate(
            resourceID: id,
            certificateType: certificateType,
            displayName: boundedString(attributes["displayName"] as? String),
            name: boundedString(attributes["name"] as? String),
            serialNumber: boundedString(attributes["serialNumber"] as? String),
            platform: boundedString(attributes["platform"] as? String),
            expirationDate: apiDate(attributes["expirationDate"] as? String),
            isActivated: booleanValue(attributes["activated"]))
    }

    private static func decodeProfile(_ item: [String: Any]) -> AppStoreConnectProfile? {
        guard item["type"] as? String == "profiles",
            let id = item["id"] as? String, isSafeResourceIdentifier(id),
            let attributes = item["attributes"] as? [String: Any],
            let name = boundedString(attributes["name"] as? String)
        else { return nil }
        var bundleIDResourceID: String?
        if let relationships = item["relationships"] as? [String: Any],
            let bundle = relationships["bundleId"] as? [String: Any],
            let linkage = bundle["data"] as? [String: Any],
            linkage["type"] as? String == "bundleIds",
            let linkedID = linkage["id"] as? String,
            isSafeResourceIdentifier(linkedID)
        {
            bundleIDResourceID = linkedID
        }
        return AppStoreConnectProfile(
            resourceID: id,
            name: name,
            uuid: boundedString(attributes["uuid"] as? String),
            profileType: boundedToken(attributes["profileType"] as? String),
            profileState: boundedToken(attributes["profileState"] as? String),
            platform: boundedString(attributes["platform"] as? String),
            expirationDate: apiDate(attributes["expirationDate"] as? String),
            createdDate: apiDate(attributes["createdDate"] as? String),
            bundleIDResourceID: bundleIDResourceID)
    }

    /// A non-empty, length-bounded string without control characters, or
    /// `nil` when the server value is unusable. Used for optional summary
    /// fields so one malformed attribute cannot poison a whole inventory.
    private static func boundedString(_ value: String?) -> String? {
        guard let value, (1...255).contains(value.utf8.count),
            !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else { return nil }
        return value
    }

    /// An uppercase-token string such as a certificate or profile type, or
    /// `nil` when the value does not have that shape. Unknown future token
    /// values still decode; only the filter allowlists are closed.
    private static func boundedToken(_ value: String?) -> String? {
        guard let value = boundedString(value), value.utf8.count <= 64,
            value.utf8.allSatisfy({
                (65...90).contains($0) || (48...57).contains($0) || $0 == 95
            })
        else { return nil }
        return value
    }

    private static func booleanValue(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber,
            CFGetTypeID(number) == CFBooleanGetTypeID()
        else { return nil }
        return number.boolValue
    }

    /// Parses Apple's date-time strings, with and without fractional
    /// seconds. Unparseable values stay `nil` rather than failing the item.
    private static func apiDate(_ value: String?) -> Date? {
        guard let value, (1...64).contains(value.utf8.count) else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: value) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: value)
    }

    private static func decodeBundleIdentifier(_ item: [String: Any]) -> AppStoreConnectBundleID? {
        guard item["type"] as? String == "bundleIds",
            let id = item["id"] as? String, isSafeResourceIdentifier(id),
            let attributes = item["attributes"] as? [String: Any],
            let identifier = attributes["identifier"] as? String,
            let name = attributes["name"] as? String,
            let platform = attributes["platform"] as? String
        else { return nil }
        return AppStoreConnectBundleID(resourceID: id, identifier: identifier, name: name, platform: platform)
    }

    private static func decodeCapability(_ item: [String: Any]) -> AppStoreConnectBundleIDCapability? {
        guard item["type"] as? String == "bundleIdCapabilities",
            let id = item["id"] as? String, isSafeResourceIdentifier(id),
            let attributes = item["attributes"] as? [String: Any],
            let type = attributes["capabilityType"] as? String
        else { return nil }
        let settings = (attributes["settings"] as? [[String: Any]] ?? []).compactMap { setting -> [String: String]? in
            let pairs = setting.compactMapValues { $0 as? String }
            return pairs.isEmpty ? nil : pairs
        }
        return AppStoreConnectBundleIDCapability(resourceID: id, capabilityType: type, settings: settings)
    }

    private static func isSafeBundleIdentifier(_ value: String) -> Bool {
        let components = value.split(separator: ".", omittingEmptySubsequences: false)
        guard value.utf8.count <= 255, components.count >= 2 else { return false }
        return components.allSatisfy { component in
            guard !component.isEmpty, component.first != "-", component.last != "-" else { return false }
            return component.utf8.allSatisfy {
                (48...57).contains($0) || (65...90).contains($0)
                    || (97...122).contains($0) || $0 == 45
            }
        }
    }

    private static func isSafeResourceIdentifier(_ value: String) -> Bool {
        (1...128).contains(value.utf8.count)
            && value.utf8.allSatisfy {
                (48...57).contains($0) || (65...90).contains($0)
                    || (97...122).contains($0) || $0 == 45
            }
    }

    private func request(
        path: String, query: [(String, String)], method: String,
        body: Data? = nil
    ) async throws -> Data {
        guard path.hasPrefix("/v1/"), !path.contains(".."),
            var components = URLComponents(url: Self.baseURL, resolvingAgainstBaseURL: false)
        else { throw AppStoreConnectAPIError.malformedResponse }
        components.percentEncodedPath = path
        if !query.isEmpty {
            components.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) }
        }
        guard let url = components.url, url.scheme == "https",
            url.host == "api.appstoreconnect.apple.com"
        else { throw AppStoreConnectAPIError.malformedResponse }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer \(try apiKey.bearerToken())", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        let (data, response) = try await http.data(for: request, maximumSize: 4 * 1_024 * 1_024)
        guard (200..<300).contains(response.statusCode) else {
            throw AppStoreConnectAPIError.httpStatus(response.statusCode)
        }
        return data
    }

    private static func isSafeDeviceIdentifier(_ value: String) -> Bool {
        (16...128).contains(value.utf8.count)
            && value.utf8.allSatisfy {
                (48...57).contains($0) || (65...90).contains($0)
                    || (97...122).contains($0) || $0 == 45
            }
    }
}

/// Keychain storage for the user-provided App Store Connect API key. This is
/// intentionally separate from GrandSlam and relay account-session entries.
public struct AppStoreConnectAPIKeyVault: Sendable {
    private struct StoredKey: Codable {
        let issuerID: String
        let keyID: String
        let privateKeyPEM: String
    }

    private let vault: CredentialVault
    private static let key = "appstoreconnect.api-key.v1"
    private static let maximumStoredBytes = 48 * 1_024

    public init(vault: CredentialVault) { self.vault = vault }

    public func load() throws -> AppStoreConnectAPIKey {
        let data = try vault.read(forKey: Self.key)
        guard data.count <= Self.maximumStoredBytes,
            let stored = try? JSONDecoder().decode(StoredKey.self, from: data)
        else { throw VaultError.unexpectedData }
        return try AppStoreConnectAPIKey(
            issuerID: stored.issuerID, keyID: stored.keyID,
            privateKeyPEM: stored.privateKeyPEM)
    }

    public func save(_ key: AppStoreConnectAPIKey) throws {
        let stored = StoredKey(
            issuerID: key.issuerID, keyID: key.keyID,
            privateKeyPEM: key.privateKeyPEM)
        let data = try JSONEncoder().encode(stored)
        guard data.count <= Self.maximumStoredBytes else { throw VaultError.unexpectedData }
        try vault.store(data, forKey: Self.key)
    }

    public func remove() throws { try vault.delete(forKey: Self.key) }
}
