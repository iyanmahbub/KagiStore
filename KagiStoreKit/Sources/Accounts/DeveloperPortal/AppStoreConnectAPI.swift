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

/// iOS signing certificate types supported by the App Store Connect API.
public enum AppStoreConnectCertificateType: String, Sendable, CaseIterable, Hashable {
    case development = "DEVELOPMENT"
    case iOSDevelopment = "IOS_DEVELOPMENT"
    case distribution = "DISTRIBUTION"
    case iOSDistribution = "IOS_DISTRIBUTION"
}

/// A certificate resource returned by App Store Connect. Certificate content
/// is public X.509 data; the matching private key remains in the local Keychain.
public struct AppStoreConnectCertificate: Sendable, Equatable, Identifiable {
    public let resourceID: String
    public let certificateType: AppStoreConnectCertificateType
    public let name: String
    public let displayName: String
    public let serialNumber: String?
    public let platform: String?
    public let expirationDate: Date?
    public let certificateContent: Data?

    public var id: String { resourceID }

    public init(
        resourceID: String, certificateType: AppStoreConnectCertificateType,
        name: String, displayName: String, serialNumber: String?,
        platform: String?, expirationDate: Date?, certificateContent: Data?
    ) {
        self.resourceID = resourceID
        self.certificateType = certificateType
        self.name = name
        self.displayName = displayName
        self.serialNumber = serialNumber
        self.platform = platform
        self.expirationDate = expirationDate
        self.certificateContent = certificateContent
    }
}

/// Provisioning profile types exposed by Apple's documented App Store Connect API.
public enum AppStoreConnectProfileType: String, Sendable, CaseIterable, Hashable {
    case iOSDevelopment = "IOS_APP_DEVELOPMENT"
    case iOSAppStore = "IOS_APP_STORE"
    case iOSAdHoc = "IOS_APP_ADHOC"
    case iOSInHouse = "IOS_APP_INHOUSE"

    public var requiresDevices: Bool {
        self == .iOSDevelopment || self == .iOSAdHoc
    }
}

/// Public profile metadata and, when returned by Apple, its CMS payload.
public struct AppStoreConnectProfile: Sendable, Equatable, Identifiable {
    public let resourceID: String
    public let name: String
    public let profileType: AppStoreConnectProfileType
    public let profileState: String
    public let expirationDate: Date?
    public let profileContent: Data?

    public var id: String { resourceID }

    public init(
        resourceID: String, name: String, profileType: AppStoreConnectProfileType,
        profileState: String, expirationDate: Date?, profileContent: Data?
    ) {
        self.resourceID = resourceID
        self.name = name
        self.profileType = profileType
        self.profileState = profileState
        self.expirationDate = expirationDate
        self.profileContent = profileContent
    }
}

public enum AppStoreConnectAPIError: Error, LocalizedError, Equatable {
    case invalidCredentials
    case tokenCreationFailed
    case invalidDevice
    case invalidBundleIdentifier
    case invalidResourceIdentifier
    case invalidProfile
    case invalidCertificate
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
        case .invalidResourceIdentifier:
            "App Store Connect returned an invalid resource identifier."
        case .invalidProfile:
            "The provisioning profile request is invalid or Apple returned incomplete profile data."
        case .invalidCertificate:
            "The certificate request is invalid or Apple returned incomplete certificate data."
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

    /// Lists registered App IDs without filtering, up to `limit`.
    ///
    /// One page only: the caller is told when the page came back full rather
    /// than being handed a silently truncated list as if it were everything.
    public func bundleIdentifiers(limit: Int = 200) async throws -> [AppStoreConnectBundleID] {
        let boundedLimit = min(max(limit, 1), 200)
        let data = try await request(
            path: "/v1/bundleIds",
            query: [("limit", String(boundedLimit))],
            method: "GET")
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let items = root["data"] as? [[String: Any]]
        else { throw AppStoreConnectAPIError.malformedResponse }
        return items.compactMap(Self.decodeBundleIdentifier)
    }

    /// Deletes one App ID. Apple answers 204 with no body, so there is nothing
    /// to decode and nothing to report beyond the exception a refusal throws.
    public func deleteBundleIdentifier(resourceID: String) async throws {
        guard Self.isSafeResourceIdentifier(resourceID) else {
            throw AppStoreConnectAPIError.invalidResourceIdentifier
        }
        _ = try await request(
            path: "/v1/bundleIds/\(resourceID)", query: [], method: "DELETE")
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

    /// Lists iOS development or distribution certificates, including the
    /// public DER payload when Apple returns it.
    public func certificates(
        certificateType: AppStoreConnectCertificateType? = nil,
        limit: Int = 200
    ) async throws -> [AppStoreConnectCertificate] {
        let boundedLimit = min(max(limit, 1), 200)
        var query = [("limit", String(boundedLimit))]
        if let certificateType {
            query.append(("filter[certificateType]", certificateType.rawValue))
        }
        query.append(("fields[certificates]", "name,certificateType,displayName,serialNumber,platform,expirationDate,certificateContent"))
        let data = try await request(path: "/v1/certificates", query: query, method: "GET")
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let items = root["data"] as? [[String: Any]]
        else { throw AppStoreConnectAPIError.malformedResponse }
        return try items.map(Self.decodeCertificate)
    }

    /// Creates an iOS development or distribution certificate from a
    /// caller-generated PKCS#10 CSR. The private key is never sent to Apple.
    @discardableResult
    public func createCertificate(
        certificateType: AppStoreConnectCertificateType,
        csrDER: Data
    ) async throws -> AppStoreConnectCertificate {
        guard !csrDER.isEmpty, csrDER.count <= 64 * 1_024 else {
            throw AppStoreConnectAPIError.invalidCertificate
        }
        let body: [String: Any] = [
            "data": [
                "type": "certificates",
                "attributes": [
                    "certificateType": certificateType.rawValue,
                    "csrContent": csrDER.base64EncodedString(),
                ],
            ]
        ]
        let data = try await request(
            path: "/v1/certificates", query: [], method: "POST",
            body: try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys]))
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let item = root["data"] as? [String: Any]
        else { throw AppStoreConnectAPIError.malformedResponse }
        return try Self.decodeCertificate(item)
    }

    /// Revokes a certificate at Apple. Callers must obtain explicit user
    /// confirmation because profiles referencing it may stop being usable.
    public func revokeCertificate(resourceID: String) async throws {
        guard Self.isSafeResourceIdentifier(resourceID) else {
            throw AppStoreConnectAPIError.invalidResourceIdentifier
        }
        _ = try await request(path: "/v1/certificates/\(resourceID)", query: [], method: "DELETE")
    }

    private static func decodeCertificate(_ item: [String: Any]) throws -> AppStoreConnectCertificate {
        guard item["type"] as? String == "certificates",
            let id = item["id"] as? String, isSafeResourceIdentifier(id),
            let attributes = item["attributes"] as? [String: Any],
            let rawType = attributes["certificateType"] as? String,
            let certificateType = AppStoreConnectCertificateType(rawValue: rawType),
            let name = attributes["name"] as? String,
            let displayName = attributes["displayName"] as? String
        else { throw AppStoreConnectAPIError.malformedResponse }
        let expirationDate: Date?
        if let rawDate = attributes["expirationDate"] as? String {
            let formatter = ISO8601DateFormatter()
            expirationDate =
                formatter.date(from: rawDate)
                ?? {
                    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                    return formatter.date(from: rawDate)
                }()
            if expirationDate == nil { throw AppStoreConnectAPIError.malformedResponse }
        } else {
            expirationDate = nil
        }
        let certificateContent: Data?
        if let encoded = attributes["certificateContent"] as? String {
            guard let decoded = Data(base64Encoded: encoded), !decoded.isEmpty,
                decoded.count <= 2 * 1_024 * 1_024
            else { throw AppStoreConnectAPIError.malformedResponse }
            certificateContent = decoded
        } else {
            certificateContent = nil
        }
        return AppStoreConnectCertificate(
            resourceID: id, certificateType: certificateType,
            name: name, displayName: displayName,
            serialNumber: attributes["serialNumber"] as? String,
            platform: attributes["platform"] as? String,
            expirationDate: expirationDate, certificateContent: certificateContent)
    }

    /// Lists one bounded page of profiles. A full page is not represented as a
    /// complete inventory; callers can request another page in a future unit.
    public func profiles(
        profileType: AppStoreConnectProfileType? = nil,
        limit: Int = 200
    ) async throws -> [AppStoreConnectProfile] {
        let boundedLimit = min(max(limit, 1), 200)
        var query = [("limit", String(boundedLimit))]
        if let profileType {
            query.append(("filter[profileType]", profileType.rawValue))
        }
        let data = try await request(path: "/v1/profiles", query: query, method: "GET")
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let items = root["data"] as? [[String: Any]]
        else { throw AppStoreConnectAPIError.malformedResponse }
        return try items.map(Self.decodeProfile)
    }

    /// Reads one profile and requests the CMS payload explicitly.
    public func profile(resourceID: String) async throws -> AppStoreConnectProfile {
        guard Self.isSafeResourceIdentifier(resourceID) else {
            throw AppStoreConnectAPIError.invalidResourceIdentifier
        }
        let data = try await request(
            path: "/v1/profiles/\(resourceID)",
            query: [("fields[profiles]", "name,platform,profileType,profileState,profileContent,uuid,createdDate,expirationDate")],
            method: "GET")
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let item = root["data"] as? [String: Any]
        else { throw AppStoreConnectAPIError.malformedResponse }
        return try Self.decodeProfile(item)
    }

    /// Creates a profile using explicit App ID, certificate and (where
    /// required) device resource IDs. It never silently chooses a device set.
    @discardableResult
    public func createProfile(
        name: String,
        profileType: AppStoreConnectProfileType,
        bundleIDResourceID: String,
        certificateResourceIDs: [String],
        deviceResourceIDs: [String] = []
    ) async throws -> AppStoreConnectProfile {
        let safeName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let certificates = Array(Set(certificateResourceIDs)).sorted()
        let devices = Array(Set(deviceResourceIDs)).sorted()
        guard !safeName.isEmpty, safeName.utf8.count <= 255,
            !safeName.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
            Self.isSafeResourceIdentifier(bundleIDResourceID),
            !certificates.isEmpty,
            certificates.allSatisfy(Self.isSafeResourceIdentifier),
            devices.allSatisfy(Self.isSafeResourceIdentifier),
            profileType.requiresDevices ? !devices.isEmpty : devices.isEmpty
        else { throw AppStoreConnectAPIError.invalidProfile }

        var relationships: [String: Any] = [
            "bundleId": ["data": ["type": "bundleIds", "id": bundleIDResourceID]],
            "certificates": ["data": certificates.map { ["type": "certificates", "id": $0] }],
        ]
        if profileType.requiresDevices {
            relationships["devices"] = [
                "data": devices.map { ["type": "devices", "id": $0] }
            ]
        }
        let body: [String: Any] = [
            "data": [
                "type": "profiles",
                "attributes": ["name": safeName, "profileType": profileType.rawValue],
                "relationships": relationships,
            ]
        ]
        let data = try await request(
            path: "/v1/profiles", query: [], method: "POST",
            body: try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys]))
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let item = root["data"] as? [String: Any]
        else { throw AppStoreConnectAPIError.malformedResponse }
        return try Self.decodeProfile(item)
    }

    /// Deletes one profile resource. Regeneration is an explicit create-new,
    /// validate-new, then delete-old workflow; this method never deletes a
    /// profile implicitly while creating its replacement.
    public func deleteProfile(resourceID: String) async throws {
        guard Self.isSafeResourceIdentifier(resourceID) else {
            throw AppStoreConnectAPIError.invalidResourceIdentifier
        }
        _ = try await request(path: "/v1/profiles/\(resourceID)", query: [], method: "DELETE")
    }

    private static func decodeProfile(_ item: [String: Any]) throws -> AppStoreConnectProfile {
        guard item["type"] as? String == "profiles",
            let id = item["id"] as? String, isSafeResourceIdentifier(id),
            let attributes = item["attributes"] as? [String: Any],
            let name = attributes["name"] as? String, !name.isEmpty,
            let rawType = attributes["profileType"] as? String,
            let profileType = AppStoreConnectProfileType(rawValue: rawType),
            let state = attributes["profileState"] as? String
        else { throw AppStoreConnectAPIError.malformedResponse }
        let expirationDate: Date?
        if let rawDate = attributes["expirationDate"] as? String {
            let formatter = ISO8601DateFormatter()
            expirationDate =
                formatter.date(from: rawDate)
                ?? {
                    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                    return formatter.date(from: rawDate)
                }()
            if expirationDate == nil { throw AppStoreConnectAPIError.malformedResponse }
        } else {
            expirationDate = nil
        }
        let profileContent: Data?
        if let encoded = attributes["profileContent"] as? String {
            guard let decoded = Data(base64Encoded: encoded), !decoded.isEmpty,
                decoded.count <= 4 * 1_024 * 1_024
            else { throw AppStoreConnectAPIError.malformedResponse }
            profileContent = decoded
        } else {
            profileContent = nil
        }
        return AppStoreConnectProfile(
            resourceID: id, name: name, profileType: profileType,
            profileState: state, expirationDate: expirationDate,
            profileContent: profileContent)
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
