// Copyright (c) KagiStore. All rights reserved.

import CryptoKit
import Foundation
import Network
import Security

/// Serializes root-certificate creation across concurrent requests.
/// The `NSLock` protects the critical section and is intentionally unchecked-Sendable.
private final class CertificateAuthorityLock: @unchecked Sendable {
    private let lock = NSLock()

    func withLock<T>(_ operation: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try operation()
    }
}

/// Creates a device-only root CA and host-specific TLS identities for local HTTPS listeners.
///
/// The root private key is generated as a permanent Keychain key and never exported. Only the
/// public root certificate is included in the removable trust profile and `.cer` export.
public enum LocalHTTPSCertificateAuthority {
    public struct Summary: Sendable, Equatable {
        public let subject: String
        public let sha256Fingerprint: String
        public let expirationDate: Date?

        public init(subject: String, sha256Fingerprint: String, expirationDate: Date?) {
            self.subject = subject
            self.sha256Fingerprint = sha256Fingerprint
            self.expirationDate = expirationDate
        }
    }

    public enum AuthorityError: LocalizedError, Equatable {
        case invalidHost(String)
        case keyUnavailable
        case certificateUnavailable
        case identityUnavailable
        case profileEncodingFailed
        case keychainFailure(Int32)

        public var errorDescription: String? {
            switch self {
            case .invalidHost(let host):
                "The local TLS certificate cannot be issued for '\(host)'."
            case .keyUnavailable:
                "The local TLS private key is unavailable in the device Keychain."
            case .certificateUnavailable:
                "The local TLS root certificate could not be created or read."
            case .identityUnavailable:
                "The local TLS certificate and private key could not be paired as a server identity."
            case .profileEncodingFailed:
                "The local TLS trust profile could not be encoded."
            case .keychainFailure(let status):
                "The local TLS certificate could not be added to Keychain (status \(status))."
            }
        }
    }

    private static let rootKeyTag = Data("com.kagistore.localhttps.root-rsa".utf8)
    private static let lock = CertificateAuthorityLock()
    private static let rootCommonName = "KagiStore Local HTTPS Root"
}

extension LocalHTTPSCertificateAuthority {
    /// Returns a `sec_identity_t` suitable for `NWProtocolTLS` and covering `host`.
    public static func identity(for host: String) throws -> sec_identity_t {
        guard let normalizedHost = LoopbackHTTPSHost.normalizedHost(host),
              LoopbackHTTPSHost.validationIssue(for: normalizedHost) == nil else {
            throw AuthorityError.invalidHost(host)
        }
        let root = try rootMaterial()
        let leafTag = keyTag(for: normalizedHost)
        let leafKey = try key(for: leafTag)
        guard let leafPublicKey = SecKeyCopyPublicKey(leafKey) else {
            throw AuthorityError.keyUnavailable
        }
        let leafURL = certificateURL(for: normalizedHost)
        let leafCertificate: Data
        if let existing = try? Data(contentsOf: leafURL),
           isTrustedLeaf(existing, host: normalizedHost, rootCertificate: root.certificate, leafPrivateKey: leafKey) {
            leafCertificate = existing
        } else {
            let now = Date()
            let created = try X509CertificateBuilder.create(.init(
                subject: normalizedHost,
                issuer: rootCommonName,
                publicKey: leafPublicKey,
                authorityPublicKey: root.publicKey,
                signingKey: root.key,
                serialNumber: try randomSerialNumber(),
                notBefore: now.addingTimeInterval(-300),
                notAfter: now.addingTimeInterval(365 * 24 * 60 * 60),
                isCertificateAuthority: false,
                subjectAlternativeNames: LoopbackHTTPSHost.certificateSubjectAlternativeNames(for: normalizedHost)
            ))
            try writeCertificate(created, to: leafURL)
            leafCertificate = created
        }
        try addCertificate(leafCertificate, label: "KagiStore TLS \(hostTag(for: normalizedHost))")
        let identity = try keychainIdentity(matching: leafCertificate)
        guard let tlsIdentity = sec_identity_create(identity) else {
            throw AuthorityError.identityUnavailable
        }
        return tlsIdentity
    }

    /// Returns the public root CA certificate, creating it on first use.
    public static func rootCertificateData() throws -> Data {
        try rootMaterial().certificate
    }

    /// Returns a removable `.mobileconfig` that trusts only the generated public root certificate.
    public static func trustProfileData(uuid: UUID = UUID()) throws -> Data {
        let certificate = try rootCertificateData()
        var certificateUUIDBytes = uuid.uuid
        certificateUUIDBytes.15 ^= 0x40
        let certificateUUID = UUID(uuid: certificateUUIDBytes)
        let certificatePayload: [String: Any] = [
            "PayloadType": "com.apple.security.root",
            "PayloadVersion": 1,
            "PayloadIdentifier": "com.kagistore.localhttps.root.\(certificateUUID.uuidString)",
            "PayloadUUID": certificateUUID.uuidString,
            "PayloadDisplayName": "KagiStore Local HTTPS Root",
            "PayloadDescription": [
                "Trusts local HTTPS certificates issued on this device.",
                "The private key stays in Keychain.",
                "After installing, enable full trust in Settings > General > About > Certificate Trust Settings."
            ].joined(separator: " "),
            "PayloadCertificateFileName": "KagiStore-Local-Root.cer",
            "PayloadContent": certificate
        ]
        let profile: [String: Any] = [
            "PayloadType": "Configuration",
            "PayloadVersion": 1,
            "PayloadIdentifier": "com.kagistore.localhttps.profile.\(uuid.uuidString)",
            "PayloadUUID": uuid.uuidString,
            "PayloadDisplayName": "KagiStore Local HTTPS Trust",
            "PayloadOrganization": "KagiStore",
            "PayloadDescription": "Optional trust for the removable on-device HTTPS server certificate authority.",
            "PayloadRemovalDisallowed": false,
            "PayloadContent": [certificatePayload]
        ]
        do {
            return try PropertyListSerialization.data(fromPropertyList: profile, format: .xml, options: 0)
        } catch {
            throw AuthorityError.profileEncodingFailed
        }
    }

    /// Writes the public trust profile into `directory` for sharing or Files export.
    public static func exportTrustProfile(to directory: URL, uuid: UUID = UUID()) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent("KagiStore-Local-HTTPS-Trust.mobileconfig")
        try trustProfileData(uuid: uuid).write(to: destination, options: [.atomic, .completeFileProtection])
        return destination
    }

    /// Reads metadata suitable for the local portal inspector; the fingerprint is SHA-256 of DER.
    public static func summary() throws -> Summary {
        let certificate = try rootCertificateData()
        guard let secCertificate = SecCertificateCreateWithData(nil, certificate as CFData) else {
            throw AuthorityError.certificateUnavailable
        }
        let subject = SecCertificateCopySubjectSummary(secCertificate) as String? ?? rootCommonName
        let expiration = certificateExpirationDate(for: secCertificate)
        let fingerprint = SHA256.hash(data: certificate).map { String(format: "%02x", $0) }.joined()
        return Summary(subject: subject, sha256Fingerprint: fingerprint, expirationDate: expiration)
    }

    private static func certificateExpirationDate(for certificate: SecCertificate) -> Date? {
        if #available(iOS 18.0, macOS 15.0, *) {
            return SecCertificateCopyNotValidAfterDate(certificate) as Date?
        }
        #if os(macOS)
            let oid = kSecOIDX509V1ValidityNotAfter
            let values = SecCertificateCopyValues(certificate, [oid] as CFArray, nil) as? [String: Any]
            let validity = values?[oid as String] as? [String: Any]
            return validity?[kSecPropertyKeyValue as String] as? Date
        #else
            // The legacy certificate-value API is macOS-only; iOS exposes a direct API starting in iOS 18.
            return nil
        #endif
    }
}

extension LocalHTTPSCertificateAuthority {
    private struct RootMaterial {
        let key: SecKey
        let publicKey: SecKey
        let certificate: Data
    }

    private static func rootMaterial() throws -> RootMaterial {
        try lock.withLock {
            let rootKey = try key(for: rootKeyTag)
            guard let publicKey = SecKeyCopyPublicKey(rootKey) else {
                throw AuthorityError.keyUnavailable
            }
            let certificateURL = rootCertificateURL
            if let stored = try? Data(contentsOf: certificateURL),
               certificateMatchesPublicKey(stored, publicKey: publicKey) {
                try addCertificate(stored, label: "KagiStore Local HTTPS Root")
                return RootMaterial(key: rootKey, publicKey: publicKey, certificate: stored)
            }
            let now = Date()
            let certificate = try X509CertificateBuilder.create(.init(
                subject: rootCommonName,
                issuer: rootCommonName,
                publicKey: publicKey,
                authorityPublicKey: publicKey,
                signingKey: rootKey,
                serialNumber: try randomSerialNumber(),
                notBefore: now.addingTimeInterval(-300),
                notAfter: now.addingTimeInterval(10 * 365 * 24 * 60 * 60),
                isCertificateAuthority: true,
                subjectAlternativeNames: []
            ))
            try writeCertificate(certificate, to: certificateURL)
            try addCertificate(certificate, label: "KagiStore Local HTTPS Root")
            return RootMaterial(key: rootKey, publicKey: publicKey, certificate: certificate)
        }
    }

    private static func securityKey(from result: CFTypeRef?) -> SecKey? {
        guard let result, CFGetTypeID(result) == SecKeyGetTypeID() else { return nil }
        // Security returns `SecKey` through `CFTypeRef`; restore its opaque handle after the ID check.
        return unsafeDowncast(result, to: SecKey.self)
    }

    private static func key(for tag: Data) throws -> SecKey {
        let query: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrApplicationTag as String: tag,
            kSecReturnRef as String: true
        ]
        var result: CFTypeRef?
        if SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
           let existing = securityKey(from: result) {
            return existing
        }
        let privateAttributes: [String: Any] = [
            kSecAttrIsPermanent as String: true,
            kSecAttrApplicationTag as String: tag,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits as String: 2_048,
            kSecPrivateKeyAttrs as String: privateAttributes
        ]
        var error: Unmanaged<CFError>?
        guard let generated = SecKeyCreateRandomKey(attributes as CFDictionary, &error) else {
            let retryStatus = SecItemCopyMatching(query as CFDictionary, &result)
            if retryStatus == errSecSuccess, let existing = securityKey(from: result) { return existing }
            if let failure = error?.takeRetainedValue() { throw failure }
            throw AuthorityError.keyUnavailable
        }
        return generated
    }

    private static func certificateMatchesPublicKey(_ certificateData: Data, publicKey: SecKey) -> Bool {
        guard let certificate = SecCertificateCreateWithData(nil, certificateData as CFData),
              let certificateKey = SecCertificateCopyKey(certificate),
              let certificateKeyData = SecKeyCopyExternalRepresentation(certificateKey, nil) as Data?,
              let expectedKeyData = SecKeyCopyExternalRepresentation(publicKey, nil) as Data? else {
            return false
        }
        return certificateKeyData == expectedKeyData
    }

    private static func isTrustedLeaf(
        _ leafData: Data,
        host: String,
        rootCertificate: Data,
        leafPrivateKey: SecKey
    ) -> Bool {
        guard let leafPublicKey = SecKeyCopyPublicKey(leafPrivateKey),
              certificateMatchesPublicKey(leafData, publicKey: leafPublicKey),
              let leaf = SecCertificateCreateWithData(nil, leafData as CFData),
              let root = SecCertificateCreateWithData(nil, rootCertificate as CFData) else {
            return false
        }
        let policy = SecPolicyCreateSSL(true, host as CFString)
        var trust: SecTrust?
        guard SecTrustCreateWithCertificates([leaf, root] as CFArray, policy, &trust) == errSecSuccess,
              let trust,
              SecTrustSetNetworkFetchAllowed(trust, false) == errSecSuccess,
              SecTrustSetAnchorCertificates(trust, [root] as CFArray) == errSecSuccess,
              SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess else {
            return false
        }
        var error: CFError?
        return SecTrustEvaluateWithError(trust, &error)
    }

    private static func keychainIdentity(matching certificateData: Data) throws -> SecIdentity {
        let query: [String: Any] = [
            kSecClass as String: kSecClassIdentity,
            kSecReturnRef as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let identities = result as? [SecIdentity] else {
            throw AuthorityError.identityUnavailable
        }
        for identity in identities {
            var candidate: SecCertificate?
            guard SecIdentityCopyCertificate(identity, &candidate) == errSecSuccess,
                  let candidate else { continue }
            if (SecCertificateCopyData(candidate) as Data) == certificateData { return identity }
        }
        throw AuthorityError.identityUnavailable
    }
}

extension LocalHTTPSCertificateAuthority {
    private static func addCertificate(_ data: Data, label: String) throws {
        guard let certificate = SecCertificateCreateWithData(nil, data as CFData) else {
            throw AuthorityError.certificateUnavailable
        }
        let status = SecItemAdd([
            kSecClass as String: kSecClassCertificate,
            kSecValueRef as String: certificate,
            kSecAttrLabel as String: label
        ] as CFDictionary, nil)
        guard status == errSecSuccess || status == errSecDuplicateItem else {
            throw AuthorityError.keychainFailure(status)
        }
    }

    private static func randomSerialNumber() throws -> Data {
        var bytes = [UInt8](repeating: 0, count: 16)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        guard status == errSecSuccess else { throw AuthorityError.keychainFailure(status) }
        bytes[0] &= 0x7F
        if bytes.allSatisfy({ $0 == 0 }) { bytes[bytes.count - 1] = 1 }
        return Data(bytes)
    }

    private static func writeCertificate(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: [.atomic, .completeFileProtection])
    }

    private static func keyTag(for host: String) -> Data {
        let digest = SHA256.hash(data: Data(host.utf8)).map { String(format: "%02x", $0) }.joined()
        return Data("com.kagistore.localhttps.leaf.\(digest)".utf8)
    }

    private static func hostTag(for host: String) -> String {
        SHA256.hash(data: Data(host.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func certificateURL(for host: String) -> URL {
        directory.appendingPathComponent("leaf-\(hostTag(for: host)).der")
    }

    private static var rootCertificateURL: URL {
        directory.appendingPathComponent("root.der")
    }

    private static var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("KagiStore/LocalHTTPS", isDirectory: true)
    }
}
