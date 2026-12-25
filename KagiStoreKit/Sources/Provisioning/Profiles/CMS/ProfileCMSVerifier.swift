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
        if case .some = try container.next() { throw VerificationError.notContentInfo }
        var ci = root.nested(contentInfo)
        guard let contentType = try ci.next(), contentType.isOID,
            DERReader.oidString(contentType, in: data) == CMSObjectIdentifier.signedData,
            let explicit = try ci.next(), explicit.tag == 0xA0
        else {
            throw VerificationError.notContentInfo
        }
        if case .some = try ci.next() { throw VerificationError.notContentInfo }
        var ex = root.nested(explicit)
        guard let signedData = try ex.next(), signedData.isSequence else {
            throw VerificationError.notSignedData
        }
        if case .some = try ex.next() { throw VerificationError.notSignedData }

        var sd = root.nested(signedData)
        let fields = try sd.all()
        // SignedData: version, digestAlgorithms, encapContentInfo,
        // certificates [0]?, crls [1]?, signerInfos SET.
        guard fields.count >= 4, fields[0].isInteger, fields[1].isSet,
            fields[2].isSequence, fields.last?.isSet == true
        else {
            throw VerificationError.notSignedData
        }
        let digestAlgorithms = fields[1]
        guard let certificates = fields.first(where: { $0.tag == 0xA0 }) else {
            throw VerificationError.certificateMissing
        }
        let signerSet = fields[fields.count - 1]
        let encap = fields[2]
        var optionalFieldIndex = 3
        if optionalFieldIndex < fields.count - 1, fields[optionalFieldIndex].tag == 0xA0 {
            optionalFieldIndex += 1
        }
        if optionalFieldIndex < fields.count - 1, fields[optionalFieldIndex].tag == 0xA1 {
            optionalFieldIndex += 1
        }
        guard optionalFieldIndex == fields.count - 1 else {
            throw VerificationError.notSignedData
        }

        // encapContentInfo: data OID, [0] EXPLICIT OCTET STRING payload.
        var eci = root.nested(encap)
        guard let dataOID = try eci.next(), dataOID.isOID,
            DERReader.oidString(dataOID, in: data) == CMSObjectIdentifier.data,
            let contentExplicit = try eci.next(), contentExplicit.tag == 0xA0
        else {
            throw VerificationError.notSignedData
        }
        if case .some = try eci.next() { throw VerificationError.notSignedData }
        var eex = root.nested(contentExplicit)
        guard let payload = try eex.next(), payload.isOctetString else {
            throw VerificationError.notSignedData
        }
        if case .some = try eex.next() { throw VerificationError.notSignedData }
        let econtent = payload.content(in: data)
        var digestSetReader = root.nested(digestAlgorithms)
        let declaredDigestOIDs = try digestSetReader.all().map {
            try algorithmIdentifierOID($0, in: data)
        }
        guard !declaredDigestOIDs.isEmpty,
            Set(declaredDigestOIDs).count == declaredDigestOIDs.count
        else {
            throw VerificationError.notSignedData
        }

        // SignerInfo: version, issuerAndSerialNumber, digestAlgorithm,
        // authenticatedAttributes?, signatureAlgorithm, encryptedDigest.
        var siReader = root.nested(signerSet)
        guard let signerInfo = try siReader.next(), signerInfo.isSequence else {
            throw VerificationError.noSignerInfo
        }
        if case .some = try siReader.next() {
            throw VerificationError.unsupportedKey  // Multiple signers are not verified.
        }
        var si = root.nested(signerInfo)
        guard let signerVersion = try si.next(), signerVersion.isInteger,
            let issuerAndSerial = try si.next(), issuerAndSerial.isSequence
        else {
            throw VerificationError.noSignerInfo
        }
        guard let digestAlgorithm = try si.next(), digestAlgorithm.isSequence else {
            throw VerificationError.noSignerInfo
        }
        guard let next = try si.next() else {
            throw VerificationError.noSignerInfo
        }
        var authenticatedAttributes: Data?
        let signatureAlgorithmElement: DERElement
        if next.tag == 0xA0 {
            authenticatedAttributes = next.content(in: data)
            guard let algorithm = try si.next(), algorithm.isSequence else {
                throw VerificationError.noSignerInfo
            }
            signatureAlgorithmElement = algorithm
        } else {
            guard next.isSequence else { throw VerificationError.noSignerInfo }
            signatureAlgorithmElement = next
        }
        guard let encryptedDigest = try si.next(), encryptedDigest.isOctetString else {
            throw VerificationError.noSignerInfo
        }
        if case .some = try si.next() {
            throw VerificationError.noSignerInfo
        }
        let signature = encryptedDigest.content(in: data)

        let digestOID = try algorithmIdentifierOID(digestAlgorithm, in: data)
        guard declaredDigestOIDs.contains(digestOID) else {
            throw VerificationError.unsupportedDigest(digestOID)
        }
        let signatureOID = try algorithmIdentifierOID(signatureAlgorithmElement, in: data)
        guard let signatureDigestOID = signatureDigestOID(for: signatureOID),
            signatureDigestOID == digestOID
        else {
            throw VerificationError.unsupportedDigest(signatureOID)
        }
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
        if case .some = try ias.next() { throw VerificationError.noSignerInfo }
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
            guard let algorithm = signatureAlgorithm(for: signatureOID) else {
                throw VerificationError.unsupportedDigest(signatureOID)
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

    /// Reads an AlgorithmIdentifier with absent or DER NULL parameters.
    private static func algorithmIdentifierOID(
        _ element: DERElement,
        in data: Data
    ) throws -> String {
        guard element.isSequence else { throw VerificationError.noSignerInfo }
        var reader = DERReader(data: data).nested(element)
        guard let oid = try reader.next(), oid.isOID else {
            throw VerificationError.noSignerInfo
        }
        if let parameters = try reader.next() {
            guard parameters.tag == 0x05, parameters.content(in: data).isEmpty else {
                throw VerificationError.unsupportedDigest(DERReader.oidString(oid, in: data))
            }
            if case .some = try reader.next() {
                throw VerificationError.noSignerInfo
            }
        }
        return DERReader.oidString(oid, in: data)
    }

    /// Digest paired with the supported CMS RSA signature identifiers.
    static func signatureDigestOID(for signatureOID: String) -> String? {
        return switch signatureOID {
        case "1.2.840.113549.1.1.5": "1.3.14.3.2.26"  // sha1WithRSAEncryption
        case "1.2.840.113549.1.1.11": "2.16.840.1.101.3.4.2.1"  // sha256WithRSAEncryption
        case "1.2.840.113549.1.1.12": "2.16.840.1.101.3.4.2.2"  // sha384WithRSAEncryption
        case "1.2.840.113549.1.1.13": "2.16.840.1.101.3.4.2.3"  // sha512WithRSAEncryption
        default: nil
        }
    }

    /// Verifies the signed messageDigest attribute against encapsulated bytes.
    private static func messageDigestMatches(
        _ attributes: Data, payload: Data,
        digestOID: String
    ) throws -> Bool {
        var root = DERReader(data: attributes)
        let fields = try root.all()
        var expectedDigest: Data?
        var hasContentType = false
        for attribute in fields where attribute.isSequence {
            var reader = root.nested(attribute)
            guard let oid = try reader.next(), oid.isOID,
                let values = try reader.next(), values.isSet
            else {
                throw VerificationError.noSignerInfo
            }
            if case .some = try reader.next() {
                throw VerificationError.noSignerInfo
            }
            var valueReader = root.nested(values)
            let attributeValues = try valueReader.all()
            switch DERReader.oidString(oid, in: attributes) {
            case "1.2.840.113549.1.9.4":  // messageDigest
                guard attributeValues.count == 1, attributeValues[0].isOctetString,
                    expectedDigest == nil
                else {
                    throw VerificationError.noSignerInfo
                }
                expectedDigest = attributeValues[0].content(in: attributes)
            case "1.2.840.113549.1.9.3":  // contentType
                guard attributeValues.count == 1, attributeValues[0].isOID,
                    DERReader.oidString(attributeValues[0], in: attributes) == CMSObjectIdentifier.data,
                    !hasContentType
                else {
                    throw VerificationError.notSignedData
                }
                hasContentType = true
            default:
                continue
            }
        }
        guard let expectedDigest, hasContentType else {
            throw VerificationError.noSignerInfo
        }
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
            case "1.2.840.113549.1.1.5":  // sha1WithRSAEncryption
                return .rsaSignatureMessagePKCS1v15SHA1
            case "1.2.840.113549.1.1.11":  // sha256WithRSAEncryption
                return .rsaSignatureMessagePKCS1v15SHA256
            case "1.2.840.113549.1.1.12":  // sha384WithRSAEncryption
                return .rsaSignatureMessagePKCS1v15SHA384
            case "1.2.840.113549.1.1.13":  // sha512WithRSAEncryption
                return .rsaSignatureMessagePKCS1v15SHA512
            default:
                return nil
            }
        }
    #endif
}
