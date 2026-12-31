//
//  PKCS12Identity.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import CryptoKit
import Foundation
#if canImport(Security)
    import Security
#endif

/// A signing identity imported from a `.p12` archive.
///
/// The identity bundles the developer certificate, its chain, and the
/// private key. KagiStore keeps the certificate's DER bytes and the parsed
/// fields (common name, team identifier, issuer, serial) in plain memory
/// because they are public; the private key itself only ever exists inside
/// the platform's key handling and is never serialized to disk by the app.
public final class PKCS12Identity: @unchecked Sendable {
    /// Upper bound shared by the file importer and keychain restore path.
    public static let maximumImportSize = 8 * 1_048_576

    public enum ImportError: LocalizedError, Equatable {
        case platformUnavailable
        case unreadable(String)
        case tooLarge
        case badPassword
        case noIdentity

        public var errorDescription: String? {
            switch self {
            case .platformUnavailable:
                return "Certificate import requires Apple Security.framework."
            case .unreadable(let reason):
                return
                    "The PKCS#12 identity could not be safely imported: \(reason). Re-export the certificate and private key together, then try again."
            case .tooLarge:
                return "The PKCS#12 file exceeds the \(PKCS12Identity.maximumImportSize)-byte import limit."
            case .badPassword:
                return "The PKCS#12 password is incorrect. Check the export password and try again."
            case .noIdentity:
                return "The PKCS#12 archive contains no certificate/private-key identity. Export both together and try again."
            }
        }
    }

    /// Whether the imported private key can perform one of the signature
    /// algorithms supported by the active signer. The key itself is never
    /// returned from this diagnostic API.
    public enum SigningKeyStatus: Equatable, Sendable {
        case available(algorithm: String)
        case unavailable
        case unsupported
    }

    /// Display label, usually the certificate's common name.
    public let label: String
    /// Certificate common name, for example "Apple Development: you@example.com".
    public let commonName: String?
    /// Team identifier read from the certificate's organizational unit.
    public let teamIdentifier: String?
    public let notBefore: Date?
    public let notAfter: Date?
    /// Leaf certificate DER bytes.
    public let certificateDER: Data
    /// Stable, non-secret SHA-256 reference used for exact identity selection.
    /// Unlike `label`, this remains unambiguous when two certificates have
    /// the same display name.
    public var stableReference: String {
        Self.fingerprint(for: certificateDER)
    }

    /// Stable SHA-256 fingerprint for a public leaf certificate.
    public static func fingerprint(for certificateDER: Data) -> String {
        SHA256.hash(certificateDER)
            .map { String(format: "%02x", $0) }
            .joined()
    }
    /// Issuer `Name` DER (tag included) for CMS `SignerInfo`.
    public let issuerDER: Data
    /// Certificate serial number bytes, big-endian.
    public let serialNumber: Data
    /// Full chain, leaf first, as DER — embedded in CMS `SignedData`.
    public let certificateChain: [Data]
    /// True only after the private key's public component was matched to this
    /// certificate during import. Archive names and PKCS#12 IDs are not used
    /// as proof of association.
    public let certificateKeyMatchVerified: Bool

    /// The signing key's actionable availability, without exposing key data.
    public var signingKeyStatus: SigningKeyStatus {
        #if canImport(Security)
            guard let privateKey else { return .unavailable }
            let attributes = SecKeyCopyAttributes(privateKey) as? [String: Any]
            let keyType = attributes?[kSecAttrKeyType as String] as? String
            let algorithm: SecKeyAlgorithm
            let name: String
            if keyType == kSecAttrKeyTypeRSA as String {
                algorithm = .rsaSignatureMessagePKCS1v15SHA256
                name = "RSA"
            } else if keyType == kSecAttrKeyTypeECSECPrimeRandom as String {
                algorithm = .ecdsaSignatureMessageX962SHA256
                name = "ECDSA"
            } else {
                return .unsupported
            }
            guard SecKeyIsAlgorithmSupported(privateKey, .sign, algorithm) else {
                return .unsupported
            }
            return .available(algorithm: name)
        #else
            return .unavailable
        #endif
    }

    #if canImport(Security)
        /// The platform identity reference, when the import produced one.
        let identity: SecIdentity?
        /// The private key that signs. Filled from `SecIdentity` or from the
        /// fallback reader when the platform refuses the file's encryption.
        let privateKey: SecKey?
    #endif

    #if canImport(Security)
        init(
            label: String, commonName: String?, teamIdentifier: String?,
            notBefore: Date? = nil, notAfter: Date?, certificateDER: Data, issuerDER: Data,
            serialNumber: Data, certificateChain: [Data],
            identity: SecIdentity?, privateKey: SecKey?
        ) {
            self.label = label
            self.commonName = commonName
            self.teamIdentifier = teamIdentifier
            self.notBefore = notBefore
            self.notAfter = notAfter
            self.certificateDER = certificateDER
            self.issuerDER = issuerDER
            self.serialNumber = serialNumber
            self.certificateChain = certificateChain
            self.certificateKeyMatchVerified = true
            self.identity = identity
            self.privateKey = privateKey
        }
    #else
        init(
            label: String, commonName: String?, teamIdentifier: String?,
            notBefore: Date? = nil, notAfter: Date?, certificateDER: Data, issuerDER: Data,
            serialNumber: Data, certificateChain: [Data]
        ) {
            self.label = label
            self.commonName = commonName
            self.teamIdentifier = teamIdentifier
            self.notBefore = notBefore
            self.notAfter = notAfter
            self.certificateDER = certificateDER
            self.issuerDER = issuerDER
            self.serialNumber = serialNumber
            self.certificateChain = certificateChain
            self.certificateKeyMatchVerified = true
        }
    #endif

    #if canImport(Security)
        /// Restores an issued-certificate identity after relaunch. Only the
        /// non-secret certificate chain and opaque Keychain tag are persisted;
        /// the private key itself remains a device-only Keychain item.
        public static func restoreIssuedCertificate(
            certificateDER: Data,
            chainDER: [Data],
            keychainApplicationTag: Data
        ) throws -> PKCS12Identity {
            let privateKey: SecKey
            if let rsaKey = try? KeychainPrivateKeyStore.copyGeneratedRSAKey(
                applicationTag: keychainApplicationTag,
                certificateDER: certificateDER)
            {
                privateKey = rsaKey
            } else {
                // Restore native-issued EC identities created before the
                // certificate request path switched to RSA-2048.
                privateKey = try KeychainPrivateKeyStore.copyECKey(
                    applicationTag: keychainApplicationTag,
                    certificateDER: certificateDER)
            }
            return try fromIssuedCertificate(
                certificateDER: certificateDER,
                chainDER: chainDER,
                privateKey: privateKey)
        }

        /// Builds a first-party signing identity from a certificate issued for
        /// a KagiStore-generated CSR. The leaf certificate must cryptographically
        /// match the private key already held in Keychain; names and team labels
        /// are not accepted as key-association evidence.
        public static func fromIssuedCertificate(
            certificateDER: Data,
            chainDER: [Data],
            privateKey: SecKey
        ) throws -> PKCS12Identity {
            guard !certificateDER.isEmpty,
                certificateDER.count <= maximumImportSize,
                chainDER.count <= 8,
                chainDER.allSatisfy({ !$0.isEmpty && $0.count <= maximumImportSize }),
                let certificate = SecCertificateCreateWithData(nil, certificateDER as CFData),
                let certificatePublicKey = SecCertificateCopyKey(certificate),
                let privatePublicKey = SecKeyCopyPublicKey(privateKey)
            else {
                throw ImportError.unreadable("the issued certificate or chain is malformed")
            }
            var certificateError: Unmanaged<CFError>?
            var privateError: Unmanaged<CFError>?
            guard
                let certificatePublicDER = SecKeyCopyExternalRepresentation(
                    certificatePublicKey, &certificateError) as Data?,
                let privatePublicDER = SecKeyCopyExternalRepresentation(
                    privatePublicKey, &privateError) as Data?,
                certificatePublicDER == privatePublicDER
            else {
                throw ImportError.unreadable("the issued certificate does not match its generated private key")
            }
            let fields: CertificateFields.Info
            do {
                fields = try CertificateFields.parse(certificateDER)
            } catch {
                throw ImportError.unreadable("the issued certificate fields are malformed")
            }
            guard let team = fields.teamIdentifier,
                fields.notBefore != nil,
                fields.notAfter != nil
            else {
                throw ImportError.unreadable("the issued certificate has no valid Apple team or validity fields")
            }
            var verifiedChain = [certificateDER]
            for item in chainDER where item != certificateDER {
                guard SecCertificateCreateWithData(nil, item as CFData) != nil else {
                    throw ImportError.unreadable("the issued certificate chain contains malformed data")
                }
                verifiedChain.append(item)
            }
            let name = fields.commonName ?? "Apple Development"
            return PKCS12Identity(
                label: name,
                commonName: fields.commonName,
                teamIdentifier: team,
                notBefore: fields.notBefore,
                notAfter: fields.notAfter,
                certificateDER: certificateDER,
                issuerDER: fields.issuerDER,
                serialNumber: fields.serialNumber,
                certificateChain: verifiedChain,
                identity: nil,
                privateKey: privateKey
            )
        }
    #endif

    /// True once the certificate's expiration has passed.
    public func isExpired(now: Date = Date()) -> Bool {
        guard let notAfter else { return false }
        return notAfter <= now
    }

    /// True only when the certificate has a parseable, current validity window.
    public func isValid(now: Date = Date()) -> Bool {
        guard let notBefore, let notAfter else { return false }
        return notBefore <= now && now < notAfter
    }

    /// Imports a `.p12` bundle with its password.
    ///
    /// The import runs through `SecPKCS12Import`, which never exposes the
    /// private key bytes to the process — only a `SecIdentity` handle that
    /// the signer passes to `SecKeyCreateSignature`.
    ///
    /// Files the platform refuses with a decoding error (the PBES2
    /// defaults OpenSSL 3 writes) fall through to a reader that verifies
    /// the archive's MAC, decrypts the bags, and builds the identity from
    /// the extracted key. A wrong password still reports `badPassword`
    /// through either path.
    public static func importFrom(_ data: Data, password: String) throws -> PKCS12Identity {
        guard data.count <= maximumImportSize else { throw ImportError.tooLarge }
        #if canImport(Security)
            let options: [String: Any] = [
                kSecImportExportPassphrase as String: password
            ]
            var rawItems: CFArray?
            let status = SecPKCS12Import(data as CFData, options as CFDictionary, &rawItems)
            switch status {
            case errSecSuccess:
                guard let items = rawItems as? [[String: Any]], let first = items.first else {
                    return try fallbackImport(data, password: password)
                }
                guard let rawIdentity = first[kSecImportItemIdentity as String] else {
                    // Imported, but no identity handle — read it ourselves.
                    return try fallbackImport(data, password: password)
                }
                guard CFGetTypeID(rawIdentity as CFTypeRef) == SecIdentityGetTypeID() else {
                    return try fallbackImport(data, password: password)
                }
                // The Core Foundation runtime type was checked immediately above;
                // bridge the verified opaque handle without a conditional CF cast.
                let identity = unsafeBitCast(rawIdentity as CFTypeRef, to: SecIdentity.self)

                var certificate: SecCertificate?
                let certStatus = SecIdentityCopyCertificate(identity, &certificate)
                guard certStatus == errSecSuccess, let certificate else {
                    throw ImportError.unreadable("certificate missing from identity")
                }
                let leafDER = SecCertificateCopyData(certificate) as Data

                var fields: CertificateFields.Info!
                do {
                    fields = try CertificateFields.parse(leafDER)
                } catch {
                    throw ImportError.unreadable("certificate fields unreadable")
                }

                var chain: [Data] = [leafDER]
                if let extra = first[kSecImportItemCertChain as String] as? [SecCertificate] {
                    for item in extra.dropFirst() {
                        chain.append(SecCertificateCopyData(item) as Data)
                    }
                }

                var privateKey: SecKey?
                let keyStatus = SecIdentityCopyPrivateKey(identity, &privateKey)
                guard keyStatus == errSecSuccess, let privateKey else {
                    throw ImportError.unreadable("the archive did not provide a usable private key")
                }
                guard Self.privateKey(privateKey, matches: certificate) else {
                    throw ImportError.unreadable("the private key does not match the selected certificate")
                }

                let name = fields.commonName ?? "Signing Certificate"
                return PKCS12Identity(
                    label: name,
                    commonName: fields.commonName,
                    teamIdentifier: fields.teamIdentifier,
                    notBefore: fields.notBefore,
                    notAfter: fields.notAfter,
                    certificateDER: leafDER,
                    issuerDER: fields.issuerDER,
                    serialNumber: fields.serialNumber,
                    certificateChain: chain,
                    identity: identity,
                    privateKey: privateKey
                )
            case errSecAuthFailed, errSecPkcs12VerifyFailure:
                throw ImportError.badPassword
            default:
                // errSecDecode and friends: the PBES2 defaults Security
                // refuses. The fallback reader verifies the MAC first, so a
                // wrong password still lands on `badPassword`.
                return try fallbackImport(data, password: password)
            }
        #else
            throw ImportError.platformUnavailable
        #endif
    }

    #if canImport(Security)
        /// Compares public-key material from Security.framework directly.
        /// Subject names, aliases and PKCS#12 localKeyID are never evidence.
        private static func privateKey(_ privateKey: SecKey, matches certificate: SecCertificate) -> Bool {
            guard let certificateKey = SecCertificateCopyKey(certificate),
                let privatePublicKey = SecKeyCopyPublicKey(privateKey)
            else { return false }
            var certificateError: Unmanaged<CFError>?
            var privateError: Unmanaged<CFError>?
            guard
                let certificatePublic = SecKeyCopyExternalRepresentation(
                    certificateKey, &certificateError) as Data?,
                let privatePublic = SecKeyCopyExternalRepresentation(
                    privatePublicKey, &privateError) as Data?
            else { return false }
            return certificatePublic == privatePublic
        }

        /// Builds an identity from the fallback reader's output.
        private static func fallbackImport(_ data: Data, password: String) throws -> PKCS12Identity {
            let parsed: PKCS12FallbackReader.Parsed
            do {
                parsed = try PKCS12FallbackReader.parse(data, password: password)
            } catch PKCS12FallbackReader.ReaderError.wrongPassword {
                throw ImportError.badPassword
            } catch PKCS12FallbackReader.ReaderError.certificateKeyMismatch {
                throw ImportError.unreadable("the private key does not match any certificate in the archive")
            } catch PKCS12FallbackReader.ReaderError.ambiguousCertificateKeyMatch {
                throw ImportError.unreadable("more than one certificate matches the private key; re-export a single identity")
            } catch PKCS12FallbackReader.ReaderError.multiplePrivateKeys {
                throw ImportError.unreadable("the archive contains multiple private keys; re-export a single identity")
            } catch PKCS12FallbackReader.ReaderError.unsupported(let reason) {
                throw ImportError.unreadable(reason)
            } catch {
                throw ImportError.unreadable("the archive structure is malformed or unsupported")
            }

            var fields: CertificateFields.Info!
            do {
                fields = try CertificateFields.parse(parsed.leafCertificate)
            } catch {
                throw ImportError.unreadable("certificate fields unreadable")
            }

            let key: SecKey
            do {
                key = try KeychainPrivateKeyStore.storeRSAKey(
                    parsed.privateKeyPKCS1,
                    certificateDER: parsed.leafCertificate
                )
            } catch {
                // Never continue with a process-only private key. Signing must
                // use a durable device-only Keychain reference or fail closed.
                throw ImportError.unreadable("private key could not be stored securely")
            }

            var chain: [Data] = [parsed.leafCertificate]
            chain.append(contentsOf: parsed.otherCertificates)

            let name = fields.commonName ?? "Signing Certificate"
            return PKCS12Identity(
                label: name,
                commonName: fields.commonName,
                teamIdentifier: fields.teamIdentifier,
                notBefore: fields.notBefore,
                notAfter: fields.notAfter,
                certificateDER: parsed.leafCertificate,
                issuerDER: fields.issuerDER,
                serialNumber: fields.serialNumber,
                certificateChain: chain,
                identity: nil,
                privateKey: key
            )
        }
    #endif

    /// Convenience for importing from a bounded, regular file URL.
    public static func importFrom(contentsOf url: URL, password: String) throws -> PKCS12Identity {
        guard url.isFileURL,
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
            values.isRegularFile == true,
            values.isSymbolicLink != true
        else {
            throw ImportError.unreadable("the selected file is not a safe regular file")
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard let data = try handle.read(upToCount: maximumImportSize + 1),
            data.count <= maximumImportSize
        else {
            throw ImportError.tooLarge
        }
        return try importFrom(data, password: password)
    }
}
