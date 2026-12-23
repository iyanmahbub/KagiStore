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
    public enum ImportError: Error, Equatable {
        case platformUnavailable
        case unreadable(String)
        case badPassword
        case noIdentity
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
        SHA256.hash(data: certificateDER)
            .map { String(format: "%02x", $0) }
            .joined()
    }
    /// Issuer `Name` DER (tag included) for CMS `SignerInfo`.
    public let issuerDER: Data
    /// Certificate serial number bytes, big-endian.
    public let serialNumber: Data
    /// Full chain, leaf first, as DER — embedded in CMS `SignedData`.
    public let certificateChain: [Data]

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
                SecIdentityCopyPrivateKey(identity, &privateKey)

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
        /// Builds an identity from the fallback reader's output.
        private static func fallbackImport(_ data: Data, password: String) throws -> PKCS12Identity {
            let parsed: PKCS12FallbackReader.Parsed
            do {
                parsed = try PKCS12FallbackReader.parse(data, password: password)
            } catch PKCS12FallbackReader.ReaderError.wrongPassword {
                throw ImportError.badPassword
            } catch {
                throw ImportError.unreadable("this identity is not readable")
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

    /// Convenience for importing from a file URL.
    public static func importFrom(contentsOf url: URL, password: String) throws -> PKCS12Identity {
        try importFrom(Data(contentsOf: url), password: password)
    }
}
