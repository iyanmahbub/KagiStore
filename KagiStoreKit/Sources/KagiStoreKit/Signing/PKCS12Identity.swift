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
    public let notAfter: Date?
    /// Leaf certificate DER bytes.
    public let certificateDER: Data
    /// Issuer `Name` DER (tag included) for CMS `SignerInfo`.
    public let issuerDER: Data
    /// Certificate serial number bytes, big-endian.
    public let serialNumber: Data
    /// Full chain, leaf first, as DER — embedded in CMS `SignedData`.
    public let certificateChain: [Data]

    #if canImport(Security)
    /// The platform identity reference used to produce signatures.
    let identity: SecIdentity
    #endif

    #if canImport(Security)
    init(label: String, commonName: String?, teamIdentifier: String?,
         notAfter: Date?, certificateDER: Data, issuerDER: Data,
         serialNumber: Data, certificateChain: [Data], identity: SecIdentity) {
        self.label = label
        self.commonName = commonName
        self.teamIdentifier = teamIdentifier
        self.notAfter = notAfter
        self.certificateDER = certificateDER
        self.issuerDER = issuerDER
        self.serialNumber = serialNumber
        self.certificateChain = certificateChain
        self.identity = identity
    }
    #else
    init(label: String, commonName: String?, teamIdentifier: String?,
         notAfter: Date?, certificateDER: Data, issuerDER: Data,
         serialNumber: Data, certificateChain: [Data]) {
        self.label = label
        self.commonName = commonName
        self.teamIdentifier = teamIdentifier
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

    /// Imports a `.p12` bundle with its password.
    ///
    /// The import runs through `SecPKCS12Import`, which never exposes the
    /// private key bytes to the process — only a `SecIdentity` handle that
    /// the signer passes to `SecKeyCreateSignature`.
    public static func importFrom(_ data: Data, password: String) throws -> PKCS12Identity {
        #if canImport(Security)
        let options: [String: Any] = [
            kSecImportExportPassphrase as String: password,
        ]
        var rawItems: CFArray?
        let status = SecPKCS12Import(data as CFData, options as CFDictionary, &rawItems)
        switch status {
        case errSecSuccess:
            break
        case errSecAuthFailed, errSecPkcs12VerifyFailure:
            throw ImportError.badPassword
        default:
            throw ImportError.unreadable("SecPKCS12Import failed (\(status))")
        }
        guard let items = rawItems as? [[String: Any]], let first = items.first else {
            throw ImportError.noIdentity
        }
        guard let identity = first[kSecImportItemIdentity as String] as? SecIdentity else {
            throw ImportError.noIdentity
        }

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

        let name = fields.commonName ?? "Signing Certificate"
        return PKCS12Identity(
            label: name,
            commonName: fields.commonName,
            teamIdentifier: fields.teamIdentifier,
            notAfter: fields.notAfter,
            certificateDER: leafDER,
            issuerDER: fields.issuerDER,
            serialNumber: fields.serialNumber,
            certificateChain: chain,
            identity: identity
        )
        #else
        throw ImportError.platformUnavailable
        #endif
    }

    /// Convenience for importing from a file URL.
    public static func importFrom(contentsOf url: URL, password: String) throws -> PKCS12Identity {
        try importFrom(Data(contentsOf: url), password: password)
    }
}
