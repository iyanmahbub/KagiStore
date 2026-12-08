// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation

// MARK: - Verification Helpers

extension OCSPRevocationChecker {
    func resolveIssuerCertificateDER(
        for leaf: X509CertificateSummary,
        candidates: [Data]
    ) async -> Data? {
        for candidate in candidates {
            if let summary = try? Self.parseCertificate(der: candidate),
               summary.subjectDER == Self.extractIssuerDER(fromCandidateMatch: summary, leaf: leaf)
                    || summary.commonName == leaf.issuerCommonName {
                if summary.organizationalUnit == leaf.issuerOrganizationalUnit
                    || leaf.issuerOrganizationalUnit == nil {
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

    static func extractIssuerDER(
        fromCandidateMatch candidate: X509CertificateSummary,
        leaf: X509CertificateSummary
    ) -> Data {
        _ = leaf
        return candidate.subjectDER
    }

    static func decodePEMCertificate(from data: Data) -> Data? {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        let stripped = text
            .components(separatedBy: .newlines)
            .filter { !$0.hasPrefix("-----") && !$0.isEmpty }
            .joined()
        return Data(base64Encoded: stripped)
    }

    static func appleFallbackResponderURL(for leaf: X509CertificateSummary) -> URL? {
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

    static func verifyResponseSignature(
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

    static func verifyCertificateIssuedBy(childDER: Data, issuerCert: SecCertificate) -> Bool {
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

    static func secKeyAlgorithm(forOID oid: String) -> SecKeyAlgorithm? {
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

    static func parseRevokedInfo(_ node: ASN1Node) -> (Date?, String?) {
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

    private static var crlReasonDescriptions: [UInt8: String] {
        [
            0: "Unspecified",
            1: "Key Compromise",
            2: "CA Compromise",
            3: "Affiliation Changed",
            4: "Superseded",
            5: "Cessation of Operation",
            6: "Certificate Hold",
            8: "Remove from CRL",
            9: "Privilege Withdrawn",
            10: "AA Compromise"
        ]
    }

    static func crlReasonDescription(_ code: UInt8) -> String {
        crlReasonDescriptions[code] ?? "Reason \(code)"
    }

    static func normalizedPositiveIntegerPayload(_ bytes: Data) -> Data {
        var trimmed = Array(bytes)
        while trimmed.count > 1 && trimmed[0] == 0x00 && (trimmed[1] & 0x80) == 0 {
            trimmed.removeFirst()
        }
        if let first = trimmed.first, (first & 0x80) != 0 {
            trimmed.insert(0x00, at: 0)
        }
        return Data(trimmed.isEmpty ? [0x00] : trimmed)
    }

    static func parseDistinguishedName(_ nameNode: ASN1Node) throws -> [String: String] {
        var result: [String: String] = [:]
        for rdnSet in try ASN1Reader.readChildren(of: nameNode) where rdnSet.tag == 0x31 {
            for attrSeq in try ASN1Reader.readChildren(of: rdnSet) where attrSeq.tag == 0x30 {
                let parts = try ASN1Reader.readChildren(of: attrSeq)
                guard parts.count >= 2, parts[0].tag == 0x06 else { continue }
                let oid = decodeOID(parts[0].value)
                let decodedValue = String(data: parts[1].value, encoding: .utf8)
                    ?? String(data: parts[1].value, encoding: .isoLatin1)
                if let decodedValue {
                    result[oid] = decodedValue
                }
            }
        }
        return result
    }

    static func decodeOID(_ bytes: Data) -> String {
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

    static func parseASN1Time(_ node: ASN1Node) -> Date? {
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
