//
//  ProfileCMSVerifier.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
#if canImport(CryptoKit)
    import CryptoKit
#endif
#if canImport(Security)
    import Security
#endif

/// Authenticity verification for provisioning-profile CMS envelopes.
///
/// Deliberately separate from payload extraction: `CMSExtractor`
/// reads the plist out of the envelope, this verifier proves the
/// envelope is a SignedData document whose signature matches the
/// encapsulated content and a certificate carried inside it. Parsing
/// never implies authenticity, and authenticity never depends on the
/// plist being readable.
public enum ProfileCMSVerifier {
    public enum VerificationError: Error, Equatable {
        case notContentInfo
        case notSignedData
        case noSignerInfo
        case certificateMissing
        case unsupportedDigest(String)
        case unsupportedKey
        case signatureInvalid
        case contentDigestMismatch
        case untrustedSigner
    }

    /// Verifies the CMS signature over the profile payload. Throws
    /// `VerificationError` when the envelope is malformed or the
    /// signature does not check out.
    public static func verify(_ data: Data) throws {
        let root = DERReader(data: data)

        // ContentInfo { contentType, [0] EXPLICIT SignedData }
        var container = root
        guard let contentInfo = try container.next(), contentInfo.isSequence else {
            throw VerificationError.notContentInfo
        }
        var ci = root.nested(contentInfo)
        guard let contentType = try ci.next(), contentType.isOID,
            DERReader.oidString(contentType, in: data) == "1.2.840.113549.1.7.2"
        else {
            throw VerificationError.notContentInfo
        }
        guard let explicit = try ci.next() else {
            throw VerificationError.notSignedData
        }
        var ex = root.nested(explicit)
        guard let signedData = try ex.next(), signedData.isSequence else {
            throw VerificationError.notSignedData
        }

        var sd = root.nested(signedData)
        let fields = try sd.all()
        // SignedData: version, digestAlgorithms, encapContentInfo,
        // certificates [0]?, crls [1]?, signerInfos SET.
        guard let certificates = fields.first(where: { $0.tag == 0xA0 }) else {
            throw VerificationError.certificateMissing
        }
        guard let signerSet = fields.last(where: { $0.isSet }) else {
            throw VerificationError.noSignerInfo
        }
        guard let encap = fields.first(where: { $0.isSequence }) else {
            throw VerificationError.notSignedData
        }

        // encapContentInfo: data OID, [0] EXPLICIT OCTET STRING payload.
        var eci = root.nested(encap)
        guard let dataOID = try eci.next(), dataOID.isOID,
            DERReader.oidString(dataOID, in: data) == "1.2.840.113549.1.7.1"
        else {
            throw VerificationError.notSignedData
        }
        guard let contentExplicit = try eci.next() else {
            throw VerificationError.notSignedData
        }
        var eex = root.nested(contentExplicit)
        guard let payload = try eex.next(), payload.isOctetString else {
            throw VerificationError.notSignedData
        }
        let econtent = payload.content(in: data)

        // SignerInfo: version, issuerAndSerialNumber, digestAlgorithm,
        // authenticatedAttributes?, digestEncryptionAlgorithm,
        // encryptedDigest.
        var siReader = root.nested(signerSet)
        guard let signerInfo = try siReader.next(), signerInfo.isSequence else {
            throw VerificationError.noSignerInfo
        }
        var si = root.nested(signerInfo)
        _ = try si.next()  // version
        guard let issuerAndSerial = try si.next(), issuerAndSerial.isSequence else {
            throw VerificationError.noSignerInfo
        }
        guard let digestAlgorithm = try si.next(), digestAlgorithm.isSequence else {
            throw VerificationError.noSignerInfo
        }
        guard let next = try si.next() else {
            throw VerificationError.noSignerInfo
        }
        var authenticatedAttributes: Data?
        if next.tag == 0xA0 {
            authenticatedAttributes = next.content(in: data)
            _ = try si.next()  // digestEncryptionAlgorithm
        }
        guard let encryptedDigest = try si.next(), encryptedDigest.isOctetString else {
            throw VerificationError.noSignerInfo
        }
        let signature = encryptedDigest.content(in: data)

        // Digest algorithm OID (first child of the AlgorithmIdentifier).
        var dar = root.nested(digestAlgorithm)
        guard let digestOIDElement = try dar.next(), digestOIDElement.isOID else {
            throw VerificationError.noSignerInfo
        }
        let digestOID = DERReader.oidString(digestOIDElement, in: data)
        if let authenticatedAttributes {
            guard
                try messageDigestMatches(
                    authenticatedAttributes,
                    payload: econtent,
                    digestOID: digestOID)
            else {
                throw VerificationError.contentDigestMismatch
            }
        }

        // Issuer + serial identify the signer certificate.
        var ias = root.nested(issuerAndSerial)
        guard let issuer = try ias.next(), issuer.isSequence,
            let serial = try ias.next(), serial.isInteger
        else {
            throw VerificationError.noSignerInfo
        }
        let issuerTLV = tlv(issuer, in: data)
        let serialBytes = normalizeInteger(serial.content(in: data))

        guard
            let certificate = findCertificate(
                in: certificates, issuer: issuerTLV,
                serial: serialBytes, data: data)
        else {
            throw VerificationError.certificateMissing
        }

        #if canImport(Security)
            guard let certificateRef = SecCertificateCreateWithData(nil, certificate as CFData),
                let key = SecCertificateCopyKey(certificateRef)
            else {
                throw VerificationError.unsupportedKey
            }
            guard let algorithm = signatureAlgorithm(for: digestOID) else {
                throw VerificationError.unsupportedDigest(digestOID)
            }

            // Signature input: authenticated attributes wrapped as a SET
            // when present, otherwise the encapsulated content itself.
            let signedInput: Data
            if let attributes = authenticatedAttributes {
                signedInput = DERBuilder.wrapped(tag: 0x31, content: attributes)
            } else {
                signedInput = econtent
            }

            var error: Unmanaged<CFError>?
            let ok = SecKeyVerifySignature(
                key, algorithm,
                signedInput as CFData,
                signature as CFData, &error)
            guard ok else {
                throw VerificationError.signatureInvalid
            }

            // A valid signature from an embedded, self-asserted certificate is
            // not sufficient. Evaluate the signer together with every embedded
            // certificate through the system trust store, then require an Apple
            // trust anchor before accepting a profile for signing.
            let certificatesForTrust = certificateDERs(from: certificates, data: data)
            guard certificatesForTrust.contains(certificate),
                let trustSigner = SecCertificateCreateWithData(nil, certificate as CFData)
            else {
                throw VerificationError.certificateMissing
            }
            let trustCertificates =
                [trustSigner]
                + certificatesForTrust
                .filter { $0 != certificate }
                .compactMap { SecCertificateCreateWithData(nil, $0 as CFData) }
            var trust: SecTrust?
            guard
                SecTrustCreateWithCertificates(
                    trustCertificates as CFArray,
                    SecPolicyCreateBasicX509(), &trust) == errSecSuccess,
                let trust
            else {
                throw VerificationError.untrustedSigner
            }
            var trustError: CFError?
            guard SecTrustEvaluateWithError(trust, &trustError),
                let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
                let root = chain.last
            else {
                throw VerificationError.untrustedSigner
            }
            let chainDERs = chain.map { SecCertificateCopyData($0) as Data }
            guard AppleWWDRTrustPolicy.containsPinnedAppleRoot(in: [SecCertificateCopyData(root) as Data]),
                AppleWWDRTrustPolicy.containsPinnedIntermediate(in: chainDERs)
            else {
                throw VerificationError.untrustedSigner
            }
        #else
            throw VerificationError.unsupportedKey
        #endif
    }

    // MARK: - Helpers

    /// Verifies the signed messageDigest attribute against encapsulated bytes.
    private static func messageDigestMatches(
        _ attributes: Data, payload: Data,
        digestOID: String
    ) throws -> Bool {
        var root = DERReader(data: attributes)
        let fields = try root.all()
        var expectedDigest: Data?
        for attribute in fields where attribute.isSequence {
            var reader = root.nested(attribute)
            guard let oid = try reader.next(), oid.isOID,
                DERReader.oidString(oid, in: attributes) == "1.2.840.113549.1.9.4"
            else { continue }
            let remaining = try reader.all()
            guard remaining.count == 1, let values = remaining.first,
                values.isSet
            else {
                throw VerificationError.noSignerInfo
            }
            var valueReader = root.nested(values)
            let digestValues = try valueReader.all()
            guard digestValues.count == 1, digestValues[0].isOctetString,
                expectedDigest == nil
            else {
                throw VerificationError.noSignerInfo
            }
            expectedDigest = digestValues[0].content(in: attributes)
        }
        guard let expectedDigest else { throw VerificationError.noSignerInfo }
        #if canImport(CryptoKit)
            let actual: Data
            switch digestOID {
            case "1.3.14.3.2.26": actual = Data(Insecure.SHA1.hash(data: payload))
            case "2.16.840.1.101.3.4.2.1": actual = Data(CryptoKit.SHA256.hash(data: payload))
            case "2.16.840.1.101.3.4.2.2": actual = Data(SHA384.hash(data: payload))
            case "2.16.840.1.101.3.4.2.3": actual = Data(SHA512.hash(data: payload))
            default: throw VerificationError.unsupportedDigest(digestOID)
            }
            return expectedDigest == actual
        #else
            throw VerificationError.unsupportedDigest(digestOID)
        #endif
    }

    /// DER certificates carried by SignedData's [0] certificate set.
    private static func certificateDERs(from element: DERElement, data: Data) -> [Data] {
        let bag = Data(element.content(in: data))
        var reader = DERReader(data: bag)
        guard let elements = try? reader.all() else { return [] }
        return elements.filter(\.isSequence).compactMap { item in
            let start = item.contentRange.lowerBound - item.headerLength
            guard start >= 0, item.contentRange.upperBound <= bag.count else { return nil }
            return Data(bag[start..<item.contentRange.upperBound])
        }
    }

    /// Full TLV bytes (header + content) of one element.
    private static func tlv(_ element: DERElement, in data: Data) -> Data {
        let start = element.contentRange.lowerBound - element.headerLength
        return Data(data[start..<element.contentRange.upperBound])
    }

    /// Compares integer encodings ignoring a leading sign zero.
    private static func normalizeInteger(_ bytes: Data) -> Data {
        var result = bytes
        while result.count > 1, result.first == 0x00 {
            result.removeFirst()
        }
        return result
    }

    /// Finds the certificate in the bag whose issuer and serial match.
    private static func findCertificate(
        in certificates: DERElement,
        issuer: Data, serial: Data,
        data: Data
    ) -> Data? {
        let bag = Data(certificates.content(in: data))
        var reader = DERReader(data: bag)
        while let certificate = try? reader.next(), certificate.isSequence {
            let start = certificate.contentRange.lowerBound - certificate.headerLength
            guard start >= 0, certificate.contentRange.upperBound <= bag.count else {
                continue
            }
            let certData = Data(bag[start..<certificate.contentRange.upperBound])
            var certReader = DERReader(data: certData)
            guard let certSequence = try? certReader.all().first,
                certSequence.isSequence
            else { continue }
            var body = DERReader(data: certData).nested(certSequence)
            guard let tbs = try? body.next(), tbs.isSequence else { continue }
            var tbsReader = DERReader(data: certData).nested(tbs)
            var children = (try? tbsReader.all()) ?? []
            // tbsCertificate: [0] version?, serialNumber, signature,
            // issuer.
            if let first = children.first, first.tag == 0xA0 {
                children.removeFirst()
            }
            guard children.count >= 3,
                children[0].isInteger, children[2].isSequence
            else { continue }
            let certSerial = normalizeInteger(children[0].content(in: certData))
            let certIssuer = tlv(children[2], in: certData)
            if certSerial == serial && certIssuer == issuer {
                return certData
            }
        }
        return nil
    }

    #if canImport(Security)
        private static func signatureAlgorithm(for oid: String) -> SecKeyAlgorithm? {
            switch oid {
            case "1.2.840.113549.2.5":  // sha1
                return .rsaSignatureMessagePKCS1v15SHA1
            case "2.16.840.1.101.3.4.2.1":  // sha256
                return .rsaSignatureMessagePKCS1v15SHA256
            case "2.16.840.1.101.3.4.2.2":  // sha384
                return .rsaSignatureMessagePKCS1v15SHA384
            case "2.16.840.1.101.3.4.2.3":  // sha512
                return .rsaSignatureMessagePKCS1v15SHA512
            default:
                return nil
            }
        }
    #endif
}
