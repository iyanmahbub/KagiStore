// Copyright (c) KagiStore. All rights reserved.

import CryptoKit
import Foundation
import KagiFoundation
import Security
import Storage

/// Queries the certificate revocation responder and cryptographically verifies
/// the signed `BasicOCSPResponse`.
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
        await DiagnosticLogger.shared.record(
            domain: .certificates,
            operation: "ocsp-check",
            stage: "identity-read",
            severity: .trace,
            humanSummary: "Preparing certificate revocation check."
        )
        guard let extracted = Self.extractCertificatesFromPKCS12(data: p12Data, password: password) else {
            await DiagnosticLogger.shared.record(
                domain: .certificates,
                operation: "ocsp-check",
                stage: "identity-read-failed",
                severity: .warning,
                humanSummary: "Certificate identity could not be opened for revocation checking."
            )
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
        await DiagnosticLogger.shared.record(
            domain: .certificates,
            operation: "ocsp-check",
            stage: "certificate-parse",
            severity: .trace,
            humanSummary: "Parsing certificate metadata for revocation check."
        )
        guard let leaf = try? Self.parseCertificate(der: leafDER) else {
            await DiagnosticLogger.shared.record(
                domain: .certificates,
                operation: "ocsp-check",
                stage: "certificate-parse-failed",
                severity: .warning,
                humanSummary: "Certificate metadata could not be parsed."
            )
            return .checkFailed
        }
        guard let responderURL = leaf.ocspResponderURL ?? Self.appleFallbackResponderURL(for: leaf) else {
            await DiagnosticLogger.shared.record(
                domain: .certificates,
                operation: "ocsp-check",
                stage: "responder-unavailable",
                severity: .warning,
                humanSummary: "No certificate revocation responder was available."
            )
            return .checkFailed
        }

        let resolvedIssuerDER = await resolveIssuerCertificateDER(
            for: leaf,
            candidates: additionalIssuerCertificatesDER
        )
        guard let issuerDER = resolvedIssuerDER,
              let issuer = try? Self.parseCertificate(der: issuerDER) else {
            await DiagnosticLogger.shared.record(
                domain: .certificates,
                operation: "ocsp-check",
                stage: "issuer-resolution-failed",
                severity: .warning,
                humanSummary: "The certificate issuer could not be resolved."
            )
            return .checkFailed
        }

        let requestDER = Self.buildOCSPRequestDER(leaf: leaf, issuer: issuer)
        var request = URLRequest(url: responderURL)
        request.httpMethod = "POST"
        request.httpBody = requestDER
        request.setValue("application/ocsp-request", forHTTPHeaderField: "Content-Type")
        request.setValue("application/ocsp-response", forHTTPHeaderField: "Accept")

        do {
            await DiagnosticLogger.shared.record(
                domain: .network,
                operation: "ocsp-request",
                stage: "request-started",
                severity: .trace,
                humanSummary: "Sending certificate status request.",
                state: ["host": responderURL.host ?? "unknown", "scheme": responderURL.scheme ?? "unknown"]
            )
            let (responseData, httpResponse) = try await transport.send(request: request)
            guard (200..<300).contains(httpResponse.statusCode), !responseData.isEmpty else {
                await DiagnosticLogger.shared.record(
                    domain: .network,
                    operation: "ocsp-request",
                    stage: "http-failed",
                    severity: .warning,
                    errorCode: String(httpResponse.statusCode),
                    humanSummary: "Certificate status responder returned an invalid response.",
                    state: ["httpStatus": String(httpResponse.statusCode)]
                )
                return .checkFailed
            }
            let verdict = Self.verifyAndParseOCSPResponse(
                responseData,
                leaf: leaf,
                issuerDER: issuerDER,
                issuer: issuer
            )
            await DiagnosticLogger.shared.record(
                domain: .certificates,
                operation: "ocsp-check",
                stage: "verdict",
                severity: verdict == .checkFailed ? .warning : .info,
                humanSummary: "Certificate revocation check completed.",
                technicalDetail: verdict.displayTitle,
                state: ["httpStatus": String(httpResponse.statusCode)]
            )
            return verdict
        } catch {
            let nsError = error as NSError
            await DiagnosticLogger.shared.record(
                domain: .network,
                operation: "ocsp-request",
                stage: "transport-failed",
                severity: .warning,
                errorCode: "\(nsError.domain):\(nsError.code)",
                humanSummary: "Certificate status request could not be completed."
            )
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

    // The DER parser follows nested ASN.1 fields in validation order.
    // swiftlint:disable function_body_length cyclomatic_complexity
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
                  certIDParts.count == 4,
                  certIDParts[0].tag == 0x30,
                  certIDParts[1].tag == 0x04,
                  certIDParts[2].tag == 0x04,
                  certIDParts[3].tag == 0x02,
                  let hashAlgorithmParts = try? ASN1Reader.readChildren(of: certIDParts[0]),
                  let hashOID = hashAlgorithmParts.first, hashOID.tag == 0x06,
                  decodeOID(hashOID.value) == "1.3.14.3.2.26" else {
                continue
            }
            let respNameHash = certIDParts[1].value
            let respKeyHash = certIDParts[2].value
            let respSerialHex = certIDParts[3].value.drop { $0 == 0 }.map { String(format: "%02X", $0) }.joined()
            let normalizedRespSerial = respSerialHex.isEmpty ? "00" : respSerialHex
            let responderMatches = respNameHash == expectedNameHash
                && respKeyHash == expectedKeyHash
                && normalizedRespSerial == expectedSerial
            guard responderMatches else { continue }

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

        return .unknown
    }
    // swiftlint:enable function_body_length cyclomatic_complexity
}
