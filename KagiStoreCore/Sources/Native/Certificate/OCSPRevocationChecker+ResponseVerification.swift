// Copyright (c) KagiStore. All rights reserved.

import CryptoKit
import Foundation
import KagiFoundation

extension OCSPRevocationChecker {
    /// Verifies the cryptographic signature on `BasicOCSPResponse` and parses the matching `SingleResponse`.
    public static func verifyAndParseOCSPResponse( // swiftlint:disable:this function_body_length cyclomatic_complexity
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
}
