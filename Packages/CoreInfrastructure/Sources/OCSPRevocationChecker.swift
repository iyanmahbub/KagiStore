// Copyright (c) KagiStore. All rights reserved.

import CoreDomain
import CryptoKit
import Foundation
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
    private let transport: any OCSPTransporting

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

        let tbsChildren = try ASN1Reader.readChildren(of: topChildren[0])
        var index = 0
        if index < tbsChildren.count, tbsChildren[index].tag == 0xA0 {
            index += 1
        }
        guard tbsChildren.count >= index + 6 else { throw ASN1Error.truncated }

        let serialNode = tbsChildren[index]
        let issuerNode = tbsChildren[index + 2]
        let validityNode = tbsChildren[index + 3]
        let subjectNode = tbsChildren[index + 4]
        let spkiNode = tbsChildren[index + 5]

        guard serialNode.tag == 0x02,
              issuerNode.tag == 0x30,
              validityNode.tag == 0x30,
              subjectNode.tag == 0x30,
              spkiNode.tag == 0x30 else {
            throw ASN1Error.unexpectedTag
        }

        let serialBytes = Self.normalizedPositiveIntegerPayload(serialNode.value)
        let serialHex = serialBytes.drop { $0 == 0 }.map { String(format: "%02X", $0) }.joined()

        let issuerAttributes = try Self.parseDistinguishedName(issuerNode)
        let subjectAttributes = try Self.parseDistinguishedName(subjectNode)

        let validityChildren = try ASN1Reader.readChildren(of: validityNode)
        let notBefore = validityChildren.count > 0 ? Self.parseASN1Time(validityChildren[0]) : nil
        let notAfter = validityChildren.count > 1 ? Self.parseASN1Time(validityChildren[1]) : nil

        let spkiChildren = try ASN1Reader.readChildren(of: spkiNode)
        guard spkiChildren.count >= 2, spkiChildren[1].tag == 0x03, !spkiChildren[1].value.isEmpty else {
            throw ASN1Error.unexpectedTag
        }
        // Skip the leading unused-bits count byte of the BIT STRING.
        let publicKeyBits = Data(spkiChildren[1].value.dropFirst())

        var ocspURL: URL?
        var caIssuersURL: URL?
        for extra in tbsChildren.dropFirst(index + 6) where extra.tag == 0xA3 {
            let extSeqList = try ASN1Reader.readChildren(of: extra)
            guard let extSeq = extSeqList.first, extSeq.tag == 0x30 else { continue }
            for extNode in try ASN1Reader.readChildren(of: extSeq) where extNode.tag == 0x30 {
                let extParts = try ASN1Reader.readChildren(of: extNode)
                guard extParts.count >= 2, extParts[0].tag == 0x06 else { continue }
                let oid = Self.decodeOID(extParts[0].value)
                let octetNode = extParts[extParts.count - 1]
                guard oid == "1.3.6.1.5.5.7.1.1", octetNode.tag == 0x04 else { continue }
                let aiaSeq = try ASN1Reader.readNode(from: octetNode.value)
                guard aiaSeq.tag == 0x30 else { continue }
                for desc in try ASN1Reader.readChildren(of: aiaSeq) where desc.tag == 0x30 {
                    let descParts = try ASN1Reader.readChildren(of: desc)
                    guard descParts.count >= 2, descParts[0].tag == 0x06, descParts[1].tag == 0x86 else { continue }
                    let methodOID = Self.decodeOID(descParts[0].value)
                    if let urlText = String(data: descParts[1].value, encoding: .ascii),
                       let parsedURL = URL(string: urlText) {
                        if methodOID == "1.3.6.1.5.5.7.48.1" {
                            ocspURL = parsedURL
                        } else if methodOID == "1.3.6.1.5.5.7.48.2" {
                            caIssuersURL = parsedURL
                        }
                    }
                }
            }
        }

        return X509CertificateSummary(
            commonName: subjectAttributes["2.5.4.3"] ?? "Certificate",
            organization: subjectAttributes["2.5.4.10"],
            organizationalUnit: subjectAttributes["2.5.4.11"],
            issuerCommonName: issuerAttributes["2.5.4.3"] ?? "Apple Worldwide Developer Relations Certification Authority",
            issuerOrganizationalUnit: issuerAttributes["2.5.4.11"],
            serialNumberHex: serialHex.isEmpty ? "00" : serialHex,
            notBefore: notBefore,
            notAfter: notAfter,
            ocspResponderURL: ocspURL,
            caIssuersURL: caIssuersURL,
            subjectDER: subjectNode.fullTLV,
            publicKeyBits: publicKeyBits,
            serialNumberDERPayload: serialNode.value
        )
    }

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
            if normalizedRespSerial == expectedSerial || (respNameHash == expectedNameHash && respKeyHash == expectedKeyHash && normalizedRespSerial == expectedSerial) {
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

    // MARK: - Private Helpers

    private func resolveIssuerCertificateDER(
        for leaf: X509CertificateSummary,
        candidates: [Data]
    ) async -> Data? {
        for candidate in candidates {
            if let summary = try? Self.parseCertificate(der: candidate),
               summary.subjectDER == Self.extractIssuerDER(fromCandidateMatch: summary, leaf: leaf) || summary.commonName == leaf.issuerCommonName {
                if summary.organizationalUnit == leaf.issuerOrganizationalUnit || leaf.issuerOrganizationalUnit == nil {
                    return candidate
                }
            }
        }
        if let caIssuersURL = leaf.caIssuersURL {
            var request = URLRequest(url: caIssuersURL)
            request.httpMethod = "GET"
            if let (data, response) = try? await transport.send(request: request),
               (200..<300).contains(response.statusCode),
               !data.isEmpty {
                if (try? Self.parseCertificate(der: data)) != nil {
                    return data
                }
                if let pemDecoded = Self.decodePEMCertificate(from: data),
                   (try? Self.parseCertificate(der: pemDecoded)) != nil {
                    return pemDecoded
                }
            }
        }
        return candidates.first
    }

    private static func extractIssuerDER(
        fromCandidateMatch candidate: X509CertificateSummary,
        leaf: X509CertificateSummary
    ) -> Data {
        _ = leaf
        return candidate.subjectDER
    }

    private static func decodePEMCertificate(from data: Data) -> Data? {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        let stripped = text
            .components(separatedBy: .newlines)
            .filter { !$0.hasPrefix("-----") && !$0.isEmpty }
            .joined()
        return Data(base64Encoded: stripped)
    }

    private static func appleFallbackResponderURL(for leaf: X509CertificateSummary) -> URL? {
        let ou = (leaf.issuerOrganizationalUnit ?? "").uppercased()
        let cn = leaf.issuerCommonName.lowercased()
        let endpoint: String
        switch ou {
        case "G2": endpoint = "http://ocsp.apple.com/ocsp03-wwdrg2"
        case "G3": endpoint = "http://ocsp.apple.com/ocsp03-wwdrg3"
        case "G4": endpoint = "http://ocsp.apple.com/ocsp03-wwdrg4"
        case "G5": endpoint = "http://ocsp.apple.com/ocsp03-wwdrg5"
        case "G6": endpoint = "http://ocsp.apple.com/ocsp03-wwdrg6"
        default:
            if cn.contains("worldwide developer relations") {
                endpoint = "http://ocsp.apple.com/ocsp03-wwdr01"
            } else {
                return nil
            }
        }
        return URL(string: endpoint)
    }

    private static func verifyResponseSignature(
        tbsData: Data,
        signature: Data,
        signatureOID: String,
        embeddedCertsDER: [Data],
        issuerDER: Data
    ) -> Bool {
        guard let algorithm = secKeyAlgorithm(forOID: signatureOID) else {
            return false
        }
        guard let issuerCert = SecCertificateCreateWithData(nil, issuerDER as CFData) else {
            return false
        }

        // Case 1: Signed directly by the issuing CA key.
        if let issuerKey = SecCertificateCopyKey(issuerCert),
           SecKeyVerifySignature(issuerKey, algorithm, tbsData as CFData, signature as CFData, nil) {
            return true
        }

        // Case 2: Signed by an embedded OCSP responder certificate chained to the issuer CA.
        for responderDER in embeddedCertsDER {
            guard let responderCert = SecCertificateCreateWithData(nil, responderDER as CFData),
                  let responderKey = SecCertificateCopyKey(responderCert) else {
                continue
            }
            guard SecKeyVerifySignature(responderKey, algorithm, tbsData as CFData, signature as CFData, nil) else {
                continue
            }
            // Verify that responderCert is signed by issuerCert (delegated OCSP responder RFC 6960 §4.2.2.2).
            if verifyCertificateIssuedBy(childDER: responderDER, issuerCert: issuerCert) {
                return true
            }
        }

        return false
    }

    private static func verifyCertificateIssuedBy(childDER: Data, issuerCert: SecCertificate) -> Bool {
        var trust: SecTrust?
        let policy = SecPolicyCreateBasicX509()
        let certs = [SecCertificateCreateWithData(nil, childDER as CFData), issuerCert].compactMap { $0 }
        guard certs.count == 2,
              SecTrustCreateWithCertificates(certs as CFArray, policy, &trust) == errSecSuccess,
              let trust else {
            return false
        }
        SecTrustSetAnchorCertificates(trust, [issuerCert] as CFArray)
        SecTrustSetAnchorCertificatesOnly(trust, false)
        if SecTrustEvaluateWithError(trust, nil) {
            return true
        }

        // Direct cryptographic signature check over child TBSCertificate using issuer public key
        // (covers OCSP responder certs with id-kp-OCSPSigning EKU where basic X509 policy may flag validity/EKU).
        guard let root = try? ASN1Reader.readNode(from: childDER),
              let parts = try? ASN1Reader.readChildren(of: root),
              parts.count >= 3,
              parts[0].tag == 0x30,
              parts[1].tag == 0x30,
              parts[2].tag == 0x03,
              !parts[2].value.isEmpty,
              let sigAlgParts = try? ASN1Reader.readChildren(of: parts[1]),
              let oidNode = sigAlgParts.first, oidNode.tag == 0x06,
              let alg = secKeyAlgorithm(forOID: decodeOID(oidNode.value)),
              let issuerKey = SecCertificateCopyKey(issuerCert) else {
            return false
        }
        let childTBS = parts[0].fullTLV
        let childSig = Data(parts[2].value.dropFirst())
        return SecKeyVerifySignature(issuerKey, alg, childTBS as CFData, childSig as CFData, nil)
    }

    private static func secKeyAlgorithm(forOID oid: String) -> SecKeyAlgorithm? {
        switch oid {
        case "1.2.840.113549.1.1.5": .rsaSignatureMessagePKCS1v15SHA1
        case "1.2.840.113549.1.1.11": .rsaSignatureMessagePKCS1v15SHA256
        case "1.2.840.113549.1.1.12": .rsaSignatureMessagePKCS1v15SHA384
        case "1.2.840.113549.1.1.13": .rsaSignatureMessagePKCS1v15SHA512
        case "1.2.840.10045.4.3.2": .ecdsaSignatureMessageX962SHA256
        case "1.2.840.10045.4.3.3": .ecdsaSignatureMessageX962SHA384
        case "1.2.840.10045.4.3.4": .ecdsaSignatureMessageX962SHA512
        default: nil
        }
    }

    private static func parseRevokedInfo(_ node: ASN1Node) -> (Date?, String?) {
        guard let children = try? ASN1Reader.readChildren(of: node), !children.isEmpty else {
            return (nil, nil)
        }
        let revocationDate = parseASN1Time(children[0])
        var reason: String?
        if children.count >= 2, children[1].tag == 0xA0,
           let enumNodes = try? ASN1Reader.readChildren(of: children[1]),
           let enumNode = enumNodes.first, enumNode.tag == 0x0A,
           let code = enumNode.value.first {
            reason = crlReasonDescription(code)
        }
        return (revocationDate, reason)
    }

    private static func crlReasonDescription(_ code: UInt8) -> String {
        switch code {
        case 0: "Unspecified"
        case 1: "Key Compromise"
        case 2: "CA Compromise"
        case 3: "Affiliation Changed"
        case 4: "Superseded"
        case 5: "Cessation of Operation"
        case 6: "Certificate Hold"
        case 8: "Remove from CRL"
        case 9: "Privilege Withdrawn"
        case 10: "AA Compromise"
        default: "Reason \(code)"
        }
    }

    private static func normalizedPositiveIntegerPayload(_ bytes: Data) -> Data {
        var trimmed = Array(bytes)
        while trimmed.count > 1 && trimmed[0] == 0x00 && (trimmed[1] & 0x80) == 0 {
            trimmed.removeFirst()
        }
        if let first = trimmed.first, (first & 0x80) != 0 {
            trimmed.insert(0x00, at: 0)
        }
        return Data(trimmed.isEmpty ? [0x00] : trimmed)
    }

    private static func parseDistinguishedName(_ nameNode: ASN1Node) throws -> [String: String] {
        var result: [String: String] = [:]
        for rdnSet in try ASN1Reader.readChildren(of: nameNode) where rdnSet.tag == 0x31 {
            for attrSeq in try ASN1Reader.readChildren(of: rdnSet) where attrSeq.tag == 0x30 {
                let parts = try ASN1Reader.readChildren(of: attrSeq)
                guard parts.count >= 2, parts[0].tag == 0x06 else { continue }
                let oid = decodeOID(parts[0].value)
                if let str = String(data: parts[1].value, encoding: .utf8) ?? String(data: parts[1].value, encoding: .isoLatin1) {
                    result[oid] = str
                }
            }
        }
        return result
    }

    private static func decodeOID(_ bytes: Data) -> String {
        let raw = [UInt8](bytes)
        guard let first = raw.first else { return "" }
        var components: [UInt64] = [UInt64(first / 40), UInt64(first % 40)]
        var current: UInt64 = 0
        for byte in raw.dropFirst() {
            current = (current << 7) | UInt64(byte & 0x7F)
            if (byte & 0x80) == 0 {
                components.append(current)
                current = 0
            }
        }
        return components.map(String.init).joined(separator: ".")
    }

    private static func parseASN1Time(_ node: ASN1Node) -> Date? {
        guard let raw = String(data: node.value, encoding: .ascii) else { return nil }
        let trimmed = raw.components(separatedBy: ".")[0].replacingOccurrences(of: "Z", with: "") + "Z"
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        if node.tag == 0x17 {
            formatter.dateFormat = "yyMMddHHmmss'Z'"
        } else if node.tag == 0x18 {
            formatter.dateFormat = "yyyyMMddHHmmss'Z'"
        } else {
            return nil
        }
        return formatter.date(from: trimmed)
    }
}

// MARK: - Minimal DER Reader & Writer

enum ASN1Error: Error {
    case truncated
    case invalidLength
    case unexpectedTag
}

struct ASN1Node: Sendable {
    let tag: UInt8
    let value: Data
    let fullTLV: Data
}

enum ASN1Reader {
    static func readNode(from data: Data, offset: Int = 0) throws -> ASN1Node {
        let (node, _) = try readNodeWithNextOffset(from: data, offset: offset)
        return node
    }

    static func readChildren(of node: ASN1Node) throws -> [ASN1Node] {
        var children: [ASN1Node] = []
        var offset = 0
        while offset < node.value.count {
            let (child, next) = try readNodeWithNextOffset(from: node.value, offset: offset)
            children.append(child)
            offset = next
        }
        return children
    }

    private static func readNodeWithNextOffset(from data: Data, offset: Int) throws -> (ASN1Node, Int) {
        let bytes = [UInt8](data)
        guard offset + 2 <= bytes.count else { throw ASN1Error.truncated }
        let tag = bytes[offset]
        let firstLen = bytes[offset + 1]
        var headerLength = 2
        var contentLength = 0

        if (firstLen & 0x80) == 0 {
            contentLength = Int(firstLen)
        } else {
            let octets = Int(firstLen & 0x7F)
            guard octets > 0, octets <= 4, offset + 2 + octets <= bytes.count else {
                throw ASN1Error.invalidLength
            }
            for idx in 0..<octets {
                contentLength = (contentLength << 8) | Int(bytes[offset + 2 + idx])
            }
            headerLength += octets
        }

        let end = offset + headerLength + contentLength
        guard end <= bytes.count else { throw ASN1Error.truncated }
        let startIdx = data.startIndex.advanced(by: offset)
        let valueStartIdx = data.startIndex.advanced(by: offset + headerLength)
        let endIdx = data.startIndex.advanced(by: end)

        let node = ASN1Node(
            tag: tag,
            value: data.subdata(in: valueStartIdx..<endIdx),
            fullTLV: data.subdata(in: startIdx..<endIdx)
        )
        return (node, end)
    }
}

enum ASN1Writer {
    static func tlv(tag: UInt8, value: Data) -> Data {
        var out = Data([tag])
        let length = value.count
        if length < 0x80 {
            out.append(UInt8(length))
        } else {
            var lengthBytes: [UInt8] = []
            var remaining = length
            while remaining > 0 {
                lengthBytes.insert(UInt8(remaining & 0xFF), at: 0)
                remaining >>= 8
            }
            out.append(0x80 | UInt8(lengthBytes.count))
            out.append(contentsOf: lengthBytes)
        }
        out.append(value)
        return out
    }

    static func sequence(_ elements: [Data]) -> Data {
        var payload = Data()
        for element in elements {
            payload.append(element)
        }
        return tlv(tag: 0x30, value: payload)
    }
}
