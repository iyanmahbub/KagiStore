// Copyright (c) KagiStore. All rights reserved.

import CryptoKit
import Foundation

extension OCSPRevocationChecker {
    /// The TBSCertificate members this parser needs, with version and extension context stripped.
    struct CertificateFields {
        let serial: ASN1Node
        let issuer: ASN1Node
        let validity: ASN1Node
        let subject: ASN1Node
        let spki: ASN1Node
        let extensions: [ASN1Node]
    }

    /// Positions the serial/issuer/validity/subject/SPKI members inside a TBSCertificate.
    static func certificateFields(in tbsNode: ASN1Node) throws -> CertificateFields {
        let tbsChildren = try ASN1Reader.readChildren(of: tbsNode)
        // A leading [0] EXPLICIT version field is optional in v1 certificates.
        var index = 0
        if index < tbsChildren.count, tbsChildren[index].tag == 0xA0 {
            index += 1
        }
        guard tbsChildren.count >= index + 6 else { throw ASN1Error.truncated }

        let serial = tbsChildren[index]
        let issuer = tbsChildren[index + 2]
        let validity = tbsChildren[index + 3]
        let subject = tbsChildren[index + 4]
        let spki = tbsChildren[index + 5]
        guard serial.tag == 0x02,
              issuer.tag == 0x30,
              validity.tag == 0x30,
              subject.tag == 0x30,
              spki.tag == 0x30 else {
            throw ASN1Error.unexpectedTag
        }
        let extensions = Array(tbsChildren.dropFirst(index + 6)).filter { $0.tag == 0xA3 }
        return CertificateFields(
            serial: serial,
            issuer: issuer,
            validity: validity,
            subject: subject,
            spki: spki,
            extensions: extensions
        )
    }

    /// Extracts the raw public key bits from a SubjectPublicKeyInfo sequence.
    static func subjectPublicKeyBits(from spkiNode: ASN1Node) throws -> Data {
        let spkiChildren = try ASN1Reader.readChildren(of: spkiNode)
        guard spkiChildren.count >= 2, spkiChildren[1].tag == 0x03, !spkiChildren[1].value.isEmpty else {
            throw ASN1Error.unexpectedTag
        }
        // Skip the leading unused-bits count byte of the BIT STRING.
        return Data(spkiChildren[1].value.dropFirst())
    }

    // Nested ASN.1 sequence traversal is inherently branch-heavy.
    // swiftlint:disable cyclomatic_complexity
    /// Reads the AIA extension for OCSP responder and CA Issuers endpoints.
    static func authorityInformationURLs(from extensionNodes: [ASN1Node]) throws -> (ocsp: URL?, caIssuers: URL?) {
        var ocspURL: URL?
        var caIssuersURL: URL?
        for extra in extensionNodes {
            let extSeqList = try ASN1Reader.readChildren(of: extra)
            guard let extSeq = extSeqList.first, extSeq.tag == 0x30 else { continue }
            for extNode in try ASN1Reader.readChildren(of: extSeq) where extNode.tag == 0x30 {
                let extParts = try ASN1Reader.readChildren(of: extNode)
                guard extParts.count >= 2, extParts[0].tag == 0x06 else { continue }
                let oid = Self.decodeOID(extParts[0].value)
                let octetNode = extParts[extParts.count - 1]
                guard oid == Self.authorityInformationOID, octetNode.tag == 0x04 else { continue }
                let aiaSeq = try ASN1Reader.readNode(from: octetNode.value)
                guard aiaSeq.tag == 0x30 else { continue }
                for desc in try ASN1Reader.readChildren(of: aiaSeq) where desc.tag == 0x30 {
                    let descParts = try ASN1Reader.readChildren(of: desc)
                    guard descParts.count >= 2,
                          descParts[0].tag == 0x06,
                          descParts[1].tag == 0x86 else { continue }
                    let methodOID = Self.decodeOID(descParts[0].value)
                    guard let urlText = String(data: descParts[1].value, encoding: .ascii),
                          let parsedURL = URL(string: urlText) else { continue }
                    if methodOID == "1.3.6.1.5.5.7.48.1" {
                        ocspURL = parsedURL
                    } else if methodOID == "1.3.6.1.5.5.7.48.2" {
                        caIssuersURL = parsedURL
                    }
                }
            }
        }
        return (ocspURL, caIssuersURL)
    }
    // swiftlint:enable cyclomatic_complexity

    /// Fallback issuer name when the certificate omits `commonName`.
    static var defaultIssuerCommonName: String {
        "Apple Worldwide Developer Relations Certification Authority"
    }
    /// OID of the Authority Information Access extension.
    static var authorityInformationOID: String { "1.3.6.1.5.5.7.1.1" }

    /// Constructs a RFC 6960 DER-encoded `OCSPRequest` using SHA-1 `CertID` hashing.
    public static func buildOCSPRequestDER(
        leaf: X509CertificateSummary,
        issuer: X509CertificateSummary
    ) -> Data {
        let issuerNameHash = Data(Insecure.SHA1.hash(data: issuer.subjectDER))
        let issuerKeyHash = Data(Insecure.SHA1.hash(data: issuer.publicKeyBits))

        // AlgorithmIdentifier for SHA-1 (1.3.14.3.2.26) + NULL parameters
        let sha1OID = ASN1Writer.tlv(tag: 0x06, value: Data([0x2B, 0x0E, 0x03, 0x02, 0x1A]))
        let nullParam = ASN1Writer.tlv(tag: 0x05, value: Data())
        let hashAlgorithm = ASN1Writer.sequence([sha1OID, nullParam])

        let nameHashOctet = ASN1Writer.tlv(tag: 0x04, value: issuerNameHash)
        let keyHashOctet = ASN1Writer.tlv(tag: 0x04, value: issuerKeyHash)
        let serialInteger = ASN1Writer.tlv(
            tag: 0x02,
            value: normalizedPositiveIntegerPayload(leaf.serialNumberDERPayload)
        )

        let certID = ASN1Writer.sequence([hashAlgorithm, nameHashOctet, keyHashOctet, serialInteger])
        let requestItem = ASN1Writer.sequence([certID])
        let requestList = ASN1Writer.sequence([requestItem])
        let tbsRequest = ASN1Writer.sequence([requestList])
        return ASN1Writer.sequence([tbsRequest])
    }
}
