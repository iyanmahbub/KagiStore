//
//  AnisetteVerifiedCatalog.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import CryptoKit
import Foundation

/// Production trust roots are injected into the signed app's Info.plist by
/// the release owner. Public keys are not secrets; private signing keys never
/// enter the app bundle. Multiple keys may coexist during a rotation window.
/// An absent or malformed configuration returns an empty trust store.
public enum AnisetteCatalogTrust {
    public static let infoPlistKey = "KagiStoreAnisetteTrustedPublicKeys"
    public static let maximumTrustedKeyCount = 4

    public static var trustedPublicKeys: [String: Data] {
        trustedPublicKeys(from: Bundle.main.infoDictionary)
    }

    /// Parses only owner-provisioned Info.plist values. If any entry is invalid,
    /// reject the entire set rather than silently running with partial trust.
    public static func trustedPublicKeys(
        from infoDictionary: [String: Any]?
    ) -> [String: Data] {
        guard let raw = infoDictionary?[infoPlistKey] as? [String: String],
            !raw.isEmpty,
            raw.count <= maximumTrustedKeyCount
        else { return [:] }

        var decoded: [String: Data] = [:]
        for (keyID, encoded) in raw {
            guard !keyID.isEmpty,
                keyID.utf8.count <= 64,
                keyID.unicodeScalars.allSatisfy({ $0.isASCII && !$0.properties.isWhitespace }),
                let key = Data(base64Encoded: encoded, options: []),
                key.count == 32
            else { return [:] }
            decoded[keyID] = key
        }
        return decoded
    }

    /// Fingerprints are safe to display in diagnostics; they reveal no private key.
    public static var keyFingerprints: [String: String] {
        trustedPublicKeys.mapValues { key in
            SHA256.hash(data: key).map { String(format: "%02x", $0) }.joined()
        }
    }
}

/// Signed catalog payload. The signature covers this exact logical payload,
/// encoded with JSONEncoder's sorted-key and unescaped-slash options.
public struct AnisetteCatalogPayload: Codable, Sendable, Equatable {
    public struct Server: Codable, Sendable, Equatable {
        public let id: String
        public let url: String
        public let protocolVersion: String
        public let adiImplementation: String
        public let compatibilityGroup: String?
        public let capabilities: [String]

        public init(
            id: String,
            url: String,
            protocolVersion: String,
            adiImplementation: String,
            compatibilityGroup: String? = nil,
            capabilities: [String]
        ) {
            self.id = id
            self.url = url
            self.protocolVersion = protocolVersion
            self.adiImplementation = adiImplementation
            self.compatibilityGroup = compatibilityGroup
            self.capabilities = capabilities
        }

        enum CodingKeys: String, CodingKey {
            case id, url, capabilities
            case protocolVersion = "protocol_version"
            case adiImplementation = "adi_implementation"
            case compatibilityGroup = "compatibility_group"
        }
    }

    public let schemaVersion: Int
    public let generatedAtUTC: String
    public let expiresAtUTC: String
    public let keyID: String
    public let servers: [Server]

    public init(
        schemaVersion: Int = 1,
        generatedAtUTC: String,
        expiresAtUTC: String,
        keyID: String,
        servers: [Server]
    ) {
        self.schemaVersion = schemaVersion
        self.generatedAtUTC = generatedAtUTC
        self.expiresAtUTC = expiresAtUTC
        self.keyID = keyID
        self.servers = servers
    }

    enum CodingKeys: String, CodingKey {
        case servers
        case schemaVersion = "schema_version"
        case generatedAtUTC = "generated_at_utc"
        case expiresAtUTC = "expires_at_utc"
        case keyID = "key_id"
    }
}

/// Detached Ed25519 signature over the canonical encoded payload.
public struct AnisetteSignedCatalog: Codable, Sendable, Equatable {
    public let payload: AnisetteCatalogPayload
    public let signatureBase64: String

    public init(payload: AnisetteCatalogPayload, signatureBase64: String) {
        self.payload = payload
        self.signatureBase64 = signatureBase64
    }

    enum CodingKeys: String, CodingKey {
        case payload
        case signatureBase64 = "signature_base64"
    }
}

/// A catalog whose signature, lifetime, endpoints and metadata have all passed validation.
public struct VerifiedAnisetteCatalog: Sendable, Equatable {
    public let payload: AnisetteCatalogPayload
    public let servers: [AnisetteCatalogPayload.Server]
    public let expiresAt: Date

    fileprivate init(payload: AnisetteCatalogPayload, servers: [AnisetteCatalogPayload.Server], expiresAt: Date) {
        self.payload = payload
        self.servers = servers
        self.expiresAt = expiresAt
    }

    public func serverMetadata(for endpoint: URL) -> AnisetteCatalogPayload.Server? {
        guard let canonical = AnisetteServerURL.validatedServerURL(endpoint.absoluteString)?
            .absoluteString
        else { return nil }
        return servers.first { server in
            AnisetteServerURL.validatedServerURL(server.url)?.absoluteString == canonical
        }
    }

    public func compatibilityGroup(for endpoint: URL) -> String? {
        serverMetadata(for: endpoint)?.compatibilityGroup
    }

    public func canReuseIdentity(from source: URL, to target: URL) -> Bool {
        guard let sourceMetadata = serverMetadata(for: source),
            let targetMetadata = serverMetadata(for: target),
            sourceMetadata.adiImplementation == targetMetadata.adiImplementation
        else { return false }
        return AnisetteServerCatalog.canReuseIdentity(
            from: source,
            to: target,
            sourceCompatibilityGroup: sourceMetadata.compatibilityGroup,
            targetCompatibilityGroup: targetMetadata.compatibilityGroup
        )
    }
}

/// Verification is deliberately caller-keyed. A key ID found in a downloaded
/// document is not itself a trust anchor; callers must supply pinned public keys.
public enum AnisetteCatalogVerifier {
    public static let maximumCatalogAge: TimeInterval = 48 * 60 * 60
    public static let maximumFutureSkew: TimeInterval = 5 * 60
    public static let maximumServerCount = 32
    private static let supportedCapabilities: Set<String> = [
        "client_info_v3", "provision_v3", "headers_v3",
    ]

    public static func canonicalPayloadData(for payload: AnisetteCatalogPayload) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(payload)
    }

    public static func verify(
        _ signedCatalog: AnisetteSignedCatalog,
        trustedPublicKeys: [String: Data],
        now: Date = .now
    ) -> VerifiedAnisetteCatalog? {
        let payload = signedCatalog.payload
        guard payload.schemaVersion == 1,
            !payload.keyID.isEmpty,
            let keyBytes = trustedPublicKeys[payload.keyID],
            let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: keyBytes),
            let signature = Data(base64Encoded: signedCatalog.signatureBase64),
            let message = try? canonicalPayloadData(for: payload),
            publicKey.isValidSignature(signature, for: message),
            let generated = parseDate(payload.generatedAtUTC),
            let expires = parseDate(payload.expiresAtUTC),
            generated.timeIntervalSince(now) <= maximumFutureSkew,
            expires > now,
            expires > generated,
            expires.timeIntervalSince(generated) <= maximumCatalogAge,
            payload.servers.count <= maximumServerCount
        else {
            return nil
        }

        var identifiers = Set<String>()
        var endpoints = Set<String>()
        for server in payload.servers {
            guard !server.id.isEmpty,
                server.id.count <= 64,
                identifiers.insert(server.id).inserted,
                server.protocolVersion == "v3",
                !server.adiImplementation.isEmpty,
                server.adiImplementation.count <= 64,
                server.compatibilityGroup.map({ !$0.isEmpty && $0.count <= 64 }) ?? true,
                let endpoint = AnisetteServerURL.validatedServerURL(server.url),
                endpoint.scheme?.lowercased() == "https",
                endpoint.user == nil,
                endpoint.password == nil,
                endpoint.query == nil,
                endpoint.fragment == nil,
                endpoints.insert(endpoint.absoluteString).inserted,
                !server.capabilities.isEmpty,
                Set(server.capabilities).count == server.capabilities.count,
                Set(server.capabilities).isSubset(of: supportedCapabilities),
                server.capabilities.contains("client_info_v3"),
                server.capabilities.contains("provision_v3"),
                server.capabilities.contains("headers_v3")
            else {
                return nil
            }
        }
        return VerifiedAnisetteCatalog(payload: payload, servers: payload.servers, expiresAt: expires)
    }

    private static func parseDate(_ value: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: value) { return date }
        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]
        return standard.date(from: value)
    }
}


/// Chooses an existing identity for a target only when a verified catalog
/// explicitly confirms that both endpoints share the same ADI implementation and family.
enum AnisetteIdentityRecordSelection {
    static func record(
        for target: URL,
        from recordsByServer: [String: AnisetteProvisioningRecord],
        verifiedCatalog: VerifiedAnisetteCatalog?
    ) -> AnisetteProvisioningRecord? {
        guard let targetKey = AnisetteServerCatalog.canonicalServerURL(target.absoluteString)?.absoluteString
        else { return nil }

        if let exactKey = recordsByServer.keys.sorted().first(where: {
            AnisetteServerCatalog.canonicalServerURL($0)?.absoluteString == targetKey
        }), let exact = recordsByServer[exactKey] {
            return exact
        }

        guard let verifiedCatalog else { return nil }
        for (sourceKey, record) in recordsByServer.sorted(by: { $0.key < $1.key }) {
            guard let source = AnisetteServerCatalog.canonicalServerURL(sourceKey),
                verifiedCatalog.canReuseIdentity(from: source, to: target),
                let identifier = Data(base64Encoded: record.identifierBase64),
                identifier.count == 16,
                let encodedADIPB = record.adiPBBase64,
                let adiPB = Data(base64Encoded: encodedADIPB),
                !adiPB.isEmpty
            else { continue }
            return record
        }
        return nil
    }
}

/// In-memory cache of authenticated metadata. The signed expiry, not a local
/// refresh interval, determines when compatibility declarations stop applying.
actor AnisetteVerifiedCatalogCache {
    static let shared = AnisetteVerifiedCatalogCache()
    private var catalog: VerifiedAnisetteCatalog?

    func store(_ catalog: VerifiedAnisetteCatalog) {
        self.catalog = catalog
    }

    func value(now: Date = .now) -> VerifiedAnisetteCatalog? {
        guard let cached = catalog, cached.expiresAt > now else {
            catalog = nil
            return nil
        }
        return cached
    }
}
