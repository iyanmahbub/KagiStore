// Copyright (c) KagiStore. All rights reserved.

import CryptoKit
import Foundation
import KagiStoreDomain
import Security

/// Metadata extracted from a DER-encoded X.509 certificate.
public struct X509CertificateSummary: Equatable, Hashable, Sendable {
    public var commonName: String
    public var organization: String?
    public var organizationalUnit: String?
    public var issuerCommonName: String
    public var issuerOrganizationalUnit: String?
    public var serialNumberHex: String
    public var notBefore: Date?
    public var notAfter: Date?
    public var ocspResponderURL: URL?
    public var caIssuersURL: URL?
    public var subjectDER: Data
    public var publicKeyBits: Data
    public var serialNumberDERPayload: Data

    public init(
        commonName: String,
        organization: String? = nil,
        organizationalUnit: String? = nil,
        issuerCommonName: String,
        issuerOrganizationalUnit: String? = nil,
        serialNumberHex: String,
        notBefore: Date? = nil,
        notAfter: Date? = nil,
        ocspResponderURL: URL? = nil,
        caIssuersURL: URL? = nil,
        subjectDER: Data,
        publicKeyBits: Data,
        serialNumberDERPayload: Data
    ) {
        self.commonName = commonName
        self.organization = organization
        self.organizationalUnit = organizationalUnit
        self.issuerCommonName = issuerCommonName
        self.issuerOrganizationalUnit = issuerOrganizationalUnit
        self.serialNumberHex = serialNumberHex
        self.notBefore = notBefore
        self.notAfter = notAfter
        self.ocspResponderURL = ocspResponderURL
        self.caIssuersURL = caIssuersURL
        self.subjectDER = subjectDER
        self.publicKeyBits = publicKeyBits
        self.serialNumberDERPayload = serialNumberDERPayload
    }
}

/// Network transport abstraction so OCSP revocation checks can be tested deterministically.
public protocol OCSPTransporting: Sendable {
    func send(request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

/// Default `URLSession`-backed OCSP HTTP client.
public struct URLSessionOCSPTransport: OCSPTransporting {
    public init() {}

    public func send(request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 20
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        return (data, httpResponse)
    }
}

/// Queries Apple's OCSP responder (`http://ocsp.apple.com/...`) and cryptographically verifies the signed `BasicOCSPResponse`.
public struct OCSPRevocationChecker: Sendable {
    /// Injected responder used by the verification helpers in the companion extension file.
    let transport: any OCSPTransporting

    public init(transport: any OCSPTransporting = URLSessionOCSPTransport()) {
        self.transport = transport
    }

    /// Checks revocation for a PKCS#12 archive and optional `.mobileprovision` fallback certificate list.
    public func checkPKCS12(
        data p12Data: Data,
        password: String,
        mobileProvisionData: Data? = nil
    ) async -> RevocationStatus {
        guard let extracted = Self.extractCertificatesFromPKCS12(data: p12Data, password: password) else {
            return .checkFailed
        }
        var additionalCerts = extracted.chain
        if let mobileProvisionData,
           let plist = try? MobileProvisionParser.propertyList(from: mobileProvisionData),
           let devCerts = plist["DeveloperCertificates"] as? [Data] {
            additionalCerts.append(contentsOf: devCerts)
        }
        return await checkCertificate(leafDER: extracted.leaf, additionalIssuerCertificatesDER: additionalCerts)
    }

    /// Checks revocation for a DER-encoded leaf certificate.
    public func checkCertificate(
        leafDER: Data,
        additionalIssuerCertificatesDER: [Data] = []
    ) async -> RevocationStatus {
        guard let leaf = try? Self.parseCertificate(der: leafDER) else {
            return .checkFailed
        }
        guard let responderURL = leaf.ocspResponderURL ?? Self.appleFallbackResponderURL(for: leaf) else {
            return .checkFailed
        }

        let resolvedIssuerDER = await resolveIssuerCertificateDER(
            for: leaf,
            candidates: additionalIssuerCertificatesDER
        )
        guard let issuerDER = resolvedIssuerDER,
              let issuer = try? Self.parseCertificate(der: issuerDER) else {
            return .checkFailed
        }

        let requestDER = Self.buildOCSPRequestDER(leaf: leaf, issuer: issuer)
        var request = URLRequest(url: responderURL)
        request.httpMethod = "POST"
        request.httpBody = requestDER
        request.setValue("application/ocsp-request", forHTTPHeaderField: "Content-Type")
        request.setValue("application/ocsp-response", forHTTPHeaderField: "Accept")

        do {
            let (responseData, httpResponse) = try await transport.send(request: request)
            guard (200..<300).contains(httpResponse.statusCode), !responseData.isEmpty else {
                return .checkFailed
            }
            return Self.verifyAndParseOCSPResponse(
                responseData,
                leaf: leaf,
                issuerDER: issuerDER,
                issuer: issuer
            )
        } catch {
            return .checkFailed
        }
    }

    /// Extracts leaf and chain DER certificates from PKCS#12 data using Security's `SecPKCS12Import`.
    public static func extractCertificatesFromPKCS12(
        data: Data,
        password: String
    ) -> (leaf: Data, chain: [Data])? {
        let options: [String: Any] = [kSecImportExportPassphrase as String: password]
        var importedItems: CFArray?
        let status = SecPKCS12Import(data as CFData, options as CFDictionary, &importedItems)
        guard status == errSecSuccess,
              let items = importedItems as? [[String: Any]],
              let firstItem = items.first else {
            return nil
        }

        var leafDER: Data?
        if let identityRef = firstItem[kSecImportItemIdentity as String] {
            let identity = unsafeBitCast(identityRef as AnyObject, to: SecIdentity.self)
            var certRef: SecCertificate?
            if SecIdentityCopyCertificate(identity, &certRef) == errSecSuccess, let certRef {
                leafDER = SecCertificateCopyData(certRef) as Data
            }
        }

        var chainDERs: [Data] = []
        if let certArray = firstItem[kSecImportItemCertChain as String] as? [AnyObject] {
            for element in certArray {
                let cert = unsafeBitCast(element, to: SecCertificate.self)
                let certData = SecCertificateCopyData(cert) as Data
                if leafDER == nil {
                    leafDER = certData
                } else if certData != leafDER {
                    chainDERs.append(certData)
                }
            }
        }

        guard let resolvedLeaf = leafDER else { return nil }
        return (resolvedLeaf, chainDERs)
    }

    /// Parses essential X.509 fields, AIA URLs, subject Name DER, and public key bits from a DER certificate.
    public static func parseCertificate(der: Data) throws -> X509CertificateSummary {
        let root = try ASN1Reader.readNode(from: der)
        guard root.tag == 0x30 else { throw ASN1Error.unexpectedTag }
        let topChildren = try ASN1Reader.readChildren(of: root)
        guard !topChildren.isEmpty, topChildren[0].tag == 0x30 else { throw ASN1Error.unexpectedTag }

        let fields = try certificateFields(in: topChildren[0])
        let serialBytes = Self.normalizedPositiveIntegerPayload(fields.serial.value)
        let serialHex = serialBytes.drop { $0 == 0 }.map { String(format: "%02X", $0) }.joined()
        let issuerAttributes = try Self.parseDistinguishedName(fields.issuer)
        let subjectAttributes = try Self.parseDistinguishedName(fields.subject)

        let validityChildren = try ASN1Reader.readChildren(of: fields.validity)
        let notBefore = validityChildren.isEmpty ? nil : Self.parseASN1Time(validityChildren[0])
        let notAfter = validityChildren.count > 1 ? Self.parseASN1Time(validityChildren[1]) : nil
        let publicKeyBits = try subjectPublicKeyBits(from: fields.spki)
        let urls = try authorityInformationURLs(from: fields.extensions)

        return X509CertificateSummary(
            commonName: subjectAttributes["2.5.4.3"] ?? "Certificate",
            organization: subjectAttributes["2.5.4.10"],
            organizationalUnit: subjectAttributes["2.5.4.11"],
            issuerCommonName: issuerAttributes["2.5.4.3"] ?? Self.defaultIssuerCommonName,
            issuerOrganizationalUnit: issuerAttributes["2.5.4.11"],
            serialNumberHex: serialHex.isEmpty ? "00" : serialHex,
            notBefore: notBefore,
            notAfter: notAfter,
            ocspResponderURL: urls.ocsp,
            caIssuersURL: urls.caIssuers,
            subjectDER: fields.subject.fullTLV,
            publicKeyBits: publicKeyBits,
            serialNumberDERPayload: fields.serial.value
        )
    }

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

    /// Fallback issuer name when the certificate omits `commonName`.
    static let defaultIssuerCommonName =
        "Apple Worldwide Developer Relations Certification Authority"
    /// OID of the Authority Information Access extension.
    static let authorityInformationOID = "1.3.6.1.5.5.7.1.1"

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

    /// Verifies the cryptographic signature on `BasicOCSPResponse` and parses the matching `SingleResponse`.
    public static func verifyAndParseOCSPResponse(
        _ data: Data,
        leaf: X509CertificateSummary,
        issuerDER: Data,
        issuer: X509CertificateSummary
    ) -> RevocationStatus {
        guard let outer = try? ASN1Reader.readNode(from: data), outer.tag == 0x30,
              let outerChildren = try? ASN1Reader.readChildren(of: outer),
              outerChildren.count >= 2,
              outerChildren[0].tag == 0x0A,
              let statusByte = outerChildren[0].value.first,
              statusByte == 0x00 else {
            return .checkFailed
        }

        guard outerChildren[1].tag == 0xA0,
              let respBytesSeqList = try? ASN1Reader.readChildren(of: outerChildren[1]),
              let respBytesSeq = respBytesSeqList.first, respBytesSeq.tag == 0x30,
              let respBytesParts = try? ASN1Reader.readChildren(of: respBytesSeq),
              respBytesParts.count >= 2,
              respBytesParts[0].tag == 0x06,
              decodeOID(respBytesParts[0].value) == "1.3.6.1.5.5.7.48.1.1",
              respBytesParts[1].tag == 0x04 else {
            return .checkFailed
        }

        guard let basicSeq = try? ASN1Reader.readNode(from: respBytesParts[1].value), basicSeq.tag == 0x30,
              let basicParts = try? ASN1Reader.readChildren(of: basicSeq),
              basicParts.count >= 3,
              basicParts[0].tag == 0x30,
              basicParts[1].tag == 0x30,
              basicParts[2].tag == 0x03,
              !basicParts[2].value.isEmpty else {
            return .checkFailed
        }

        let tbsResponseDataTLV = basicParts[0].fullTLV
        let signatureAlgParts = (try? ASN1Reader.readChildren(of: basicParts[1])) ?? []
        guard let algOIDNode = signatureAlgParts.first, algOIDNode.tag == 0x06 else {
            return .checkFailed
        }
        let signatureOID = decodeOID(algOIDNode.value)
        let signatureBytes = Data(basicParts[2].value.dropFirst())

        var embeddedResponderCerts: [Data] = []
        if basicParts.count >= 4, basicParts[3].tag == 0xA0,
           let certSeqList = try? ASN1Reader.readChildren(of: basicParts[3]),
           let certSeq = certSeqList.first, certSeq.tag == 0x30,
           let certNodes = try? ASN1Reader.readChildren(of: certSeq) {
            embeddedResponderCerts = certNodes.filter { $0.tag == 0x30 }.map(\.fullTLV)
        }

        guard verifyResponseSignature(
            tbsData: tbsResponseDataTLV,
            signature: signatureBytes,
            signatureOID: signatureOID,
            embeddedCertsDER: embeddedResponderCerts,
            issuerDER: issuerDER
        ) else {
            return .checkFailed
        }

        // Parse ResponseData: [0] version OPTIONAL, responderID, producedAt, responses SEQUENCE OF SingleResponse
        guard let tbsChildren = try? ASN1Reader.readChildren(of: basicParts[0]) else {
            return .checkFailed
        }
        var idx = 0
        if idx < tbsChildren.count, tbsChildren[idx].tag == 0xA0 {
            idx += 1
        }
        // responderID (0xA1 byName or 0xA2 byKey), producedAt (0x18 GeneralizedTime), responses (0x30)
        guard tbsChildren.count > idx + 2 else { return .checkFailed }
        let responsesNode = tbsChildren[idx + 2]
        guard responsesNode.tag == 0x30,
              let singleResponses = try? ASN1Reader.readChildren(of: responsesNode) else {
            return .checkFailed
        }

        let expectedSerial = leaf.serialNumberHex.uppercased()
        let expectedNameHash = Data(Insecure.SHA1.hash(data: issuer.subjectDER))
        let expectedKeyHash = Data(Insecure.SHA1.hash(data: issuer.publicKeyBits))

        for single in singleResponses where single.tag == 0x30 {
            guard let parts = try? ASN1Reader.readChildren(of: single), parts.count >= 2,
                  parts[0].tag == 0x30,
                  let certIDParts = try? ASN1Reader.readChildren(of: parts[0]),
                  certIDParts.count >= 4 else {
                continue
            }
            let respNameHash = certIDParts[1].value
            let respKeyHash = certIDParts[2].value
            let respSerialHex = certIDParts[3].value.drop { $0 == 0 }.map { String(format: "%02X", $0) }.joined()
            let normalizedRespSerial = respSerialHex.isEmpty ? "00" : respSerialHex
            let responderMatches = respNameHash == expectedNameHash
            && respKeyHash == expectedKeyHash
            && normalizedRespSerial == expectedSerial
        if normalizedRespSerial == expectedSerial || responderMatches {
                let certStatusNode = parts[1]
                switch certStatusNode.tag {
                case 0x80:
                    return .valid
                case 0xA1:
                    let (revokedDate, reasonText) = parseRevokedInfo(certStatusNode)
                    return .revoked(date: revokedDate, reason: reasonText)
                case 0x82:
                    return .unknown
                default:
                    return .checkFailed
                }
            }
        }

        return .unknown
    }
}
