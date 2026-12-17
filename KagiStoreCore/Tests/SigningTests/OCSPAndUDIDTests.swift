// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreArchives
import Security
import XCTest
@testable import Signing

final class OCSPAndUDIDTests: XCTestCase {
    func testNormalizeUDIDAcceptsModernAndLegacyFormats() {
        XCTAssertEqual(
            UDIDMatcher.normalizeUDID(" 00008130-0011223344556677 "),
            "00008130-0011223344556677"
        )
        XCTAssertTrue(UDIDMatcher.isSupportedUDID("00008130-0011223344556677"))
        XCTAssertEqual(
            UDIDMatcher.normalizeUDID(" 000081300011223344556677 "),
            "00008130-0011223344556677"
        )
        XCTAssertTrue(UDIDMatcher.isSupportedUDID("000081300011223344556677"))
        XCTAssertEqual(
            UDIDMatcher.normalizeUDID("abcdef0123456789abcdef0123456789abcdef01"),
            "ABCDEF0123456789ABCDEF0123456789ABCDEF01"
        )
        XCTAssertTrue(UDIDMatcher.isSupportedUDID("abcdef0123456789abcdef0123456789abcdef01"))
        XCTAssertFalse(UDIDMatcher.isSupportedUDID("00008130-001122334455667"))
        XCTAssertFalse(UDIDMatcher.isSupportedUDID("not-a-udid"))
    }

    func testUDIDMatcherDetectsDevelopmentInclusionCaseInsensitively() throws {
        let profileDict: [String: Any] = [
            "Name": "Dev Profile",
            "TeamIdentifier": ["ABCDE12345"],
            "TeamName": "Example Team",
            "ProvisionedDevices": ["00008130-0011223344556677", "abcdef0123456789abcdef0123456789abcdef01"],
            "Entitlements": [
                "application-identifier": "ABCDE12345.com.example.app",
                "get-task-allow": true,
                "com.apple.security.application-groups": ["group.com.example.shared"]
            ]
        ]
        let xml = try PropertyListSerialization.data(fromPropertyList: profileDict, format: .xml, options: 0)
        var mobileProvision = Data([0x30, 0x82, 0x01, 0x00])
        mobileProvision.append(xml)

        let matcher = UDIDMatcher()
        let included = try matcher.evaluate(mobileProvisionData: mobileProvision, deviceUDID: "00008130-0011223344556677".lowercased())
        XCTAssertTrue(included.isDeviceIncluded)
        XCTAssertEqual(included.distributionKind, .development)
        XCTAssertEqual(included.teamIdentifier, "ABCDE12345")
        XCTAssertEqual(included.appGroups, ["group.com.example.shared"])

        let excluded = try matcher.evaluate(mobileProvisionData: mobileProvision, deviceUDID: "00008130-9999999999999999")
        XCTAssertFalse(excluded.isDeviceIncluded)
    }

    func testUDIDMatcherRecognizesEnterpriseProvisionsAllDevices() {
        let profileDict: [String: Any] = [
            "ProvisionsAllDevices": true,
            "Entitlements": ["application-identifier": "TEAMID999.*"]
        ]
        let result = UDIDMatcher().evaluate(propertyList: profileDict, deviceUDID: "00008120-00AABBCCDDEEFF00")
        XCTAssertEqual(result.distributionKind, .enterprise)
        XCTAssertTrue(result.provisionsAllDevices)
        XCTAssertTrue(result.isDeviceIncluded)
    }

    func testZipArchiveServiceRoundTripsDeflateAndSanitizesTraversal() throws {
        let entries = [
            ZipArchiveService.Entry(path: "Payload/Demo.app/", data: Data(), isDirectory: true),
            ZipArchiveService.Entry(path: "Payload/Demo.app/Info.plist", data: Data(repeating: 0x41, count: 2048))
        ]
        let archiveData = try ZipArchiveService.writeEntries(entries)
        let decoded = try ZipArchiveService.readEntries(from: archiveData)
        XCTAssertEqual(decoded.count, 2)
        XCTAssertEqual(decoded[1].data.count, 2048)
        XCTAssertNil(ZipArchiveService.sanitizeRelativePath("../../etc/passwd"))
    }

    func testOCSPRevocationCheckerVerifiesSignedGoodAndRevokedResponses() async throws {
        let issuerKey = try Self.makeECKey()
        let leafKey = try Self.makeECKey()
        let issuerDER = try Self.makeSelfSignedCertificateDER(
            commonName: "Apple Worldwide Developer Relations Certification Authority",
            organizationalUnit: "G3",
            serial: 0x01,
            key: issuerKey,
            signerKey: issuerKey,
            ocspURL: nil
        )
        let leafDER = try Self.makeSelfSignedCertificateDER(
            commonName: "Apple Development: Test Signer",
            organizationalUnit: "TEAM12345",
            issuerCommonName: "Apple Worldwide Developer Relations Certification Authority",
            issuerOU: "G3",
            serial: 0x1234AB,
            key: leafKey,
            signerKey: issuerKey,
            ocspURL: "http://ocsp.apple.com/ocsp03-wwdrg3"
        )

        let leafSummary = try OCSPRevocationChecker.parseCertificate(der: leafDER)
        let issuerSummary = try OCSPRevocationChecker.parseCertificate(der: issuerDER)
        XCTAssertEqual(leafSummary.serialNumberHex, "1234AB")
        XCTAssertEqual(leafSummary.ocspResponderURL?.absoluteString, "http://ocsp.apple.com/ocsp03-wwdrg3")

        let goodOCSP = try Self.makeSignedBasicOCSPResponseDER(
            leaf: leafSummary,
            issuer: issuerSummary,
            signerKey: issuerKey,
            revoked: false
        )
        let goodChecker = OCSPRevocationChecker(transport: MockOCSPTransport(payload: goodOCSP))
        let validStatus = await goodChecker.checkCertificate(leafDER: leafDER, additionalIssuerCertificatesDER: [issuerDER])
        XCTAssertEqual(validStatus, .valid)

        let requestCounter = OCSPRequestCounter()
        let coalescingChecker = OCSPRevocationChecker(
            transport: CountingOCSPTransport(payload: goodOCSP, counter: requestCounter)
        )
        async let firstCoalescedStatus = coalescingChecker.checkCertificate(
            leafDER: leafDER,
            additionalIssuerCertificatesDER: [issuerDER]
        )
        async let secondCoalescedStatus = coalescingChecker.checkCertificate(
            leafDER: leafDER,
            additionalIssuerCertificatesDER: [issuerDER]
        )
        let coalescedStatuses = await (firstCoalescedStatus, secondCoalescedStatus)
        XCTAssertEqual(coalescedStatuses.0, .valid)
        XCTAssertEqual(coalescedStatuses.1, .valid)
        let coalescedRequestCount = await requestCounter.value
        XCTAssertEqual(coalescedRequestCount, 1)

        let sameSerialWrongIssuerHashOCSP = try Self.makeSignedBasicOCSPResponseDER(
            leaf: leafSummary,
            issuer: issuerSummary,
            signerKey: issuerKey,
            revoked: false,
            issuerNameHashOverride: Data(repeating: 0xA5, count: 20)
        )
        let wrongIssuerHashChecker = OCSPRevocationChecker(
            transport: MockOCSPTransport(payload: sameSerialWrongIssuerHashOCSP)
        )
        let wrongIssuerHashStatus = await wrongIssuerHashChecker.checkCertificate(
            leafDER: leafDER,
            additionalIssuerCertificatesDER: [issuerDER]
        )
        XCTAssertEqual(wrongIssuerHashStatus, .unknown)

        let revokedOCSP = try Self.makeSignedBasicOCSPResponseDER(
            leaf: leafSummary,
            issuer: issuerSummary,
            signerKey: issuerKey,
            revoked: true
        )
        let revokedChecker = OCSPRevocationChecker(transport: MockOCSPTransport(payload: revokedOCSP))
        let revokedStatus = await revokedChecker.checkCertificate(leafDER: leafDER, additionalIssuerCertificatesDER: [issuerDER])
        if case .revoked(_, let reason) = revokedStatus {
            XCTAssertEqual(reason, "Key Compromise")
        } else {
            XCTFail("Expected .revoked status, got \(revokedStatus)")
        }

        // Tampered signature must fail verification
        var tampered = revokedOCSP
        let lastIdx = tampered.count - 2
        tampered[lastIdx] ^= 0xFF
        let tamperedChecker = OCSPRevocationChecker(transport: MockOCSPTransport(payload: tampered))
        let failedStatus = await tamperedChecker.checkCertificate(leafDER: leafDER, additionalIssuerCertificatesDER: [issuerDER])
        XCTAssertEqual(failedStatus, .checkFailed)
    }

    // MARK: - Test X.509 & OCSP DER Builders

    private actor OCSPRequestCounter {
        private(set) var value = 0
        func increment() { value += 1 }
    }

    private struct CountingOCSPTransport: OCSPTransporting {
        let payload: Data
        let counter: OCSPRequestCounter

        func send(request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            await counter.increment()
            try await Task.sleep(for: .milliseconds(100))
            let url = request.url ?? URL(fileURLWithPath: "/")
            guard let response = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: nil
            ) else { throw URLError(.badServerResponse) }
            return (payload, response)
        }
    }

    private struct MockOCSPTransport: OCSPTransporting {
        let payload: Data
        func send(request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let url = request.url ?? URL(fileURLWithPath: "/")
            guard let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil) else {
                throw URLError(.badServerResponse)
            }
            return (payload, resp)
        }
    }

    private static func makeECKey() throws -> SecKey {
        let attrs: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeySizeInBits as String: 256
        ]
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateRandomKey(attrs as CFDictionary, &error) else {
            throw NSError(domain: "TestKey", code: -1)
        }
        return key
    }

    private static func makeSelfSignedCertificateDER(
        commonName: String,
        organizationalUnit: String,
        issuerCommonName: String? = nil,
        issuerOU: String? = nil,
        serial: UInt32,
        key: SecKey,
        signerKey: SecKey,
        ocspURL: String?
    ) throws -> Data {
        guard let pubKey = SecKeyCopyPublicKey(key),
              let rawPub = SecKeyCopyExternalRepresentation(pubKey, nil) as Data? else {
            throw NSError(domain: "TestCert", code: -1)
        }

        let ecdsaSHA256Alg = ASN1Writer.sequence([
            ASN1Writer.tlv(tag: 0x06, value: Data([0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x04, 0x03, 0x02]))
        ])
        let spki = ASN1Writer.sequence([
            ASN1Writer.sequence([
                ASN1Writer.tlv(tag: 0x06, value: Data([0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x02, 0x01])),
                ASN1Writer.tlv(tag: 0x06, value: Data([0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x03, 0x01, 0x07]))
            ]),
            ASN1Writer.tlv(tag: 0x03, value: Data([0x00]) + rawPub)
        ])

        let version = ASN1Writer.tlv(tag: 0xA0, value: ASN1Writer.tlv(tag: 0x02, value: Data([0x02])))
        var serialBytes: [UInt8] = [
            UInt8((serial >> 16) & 0xFF),
            UInt8((serial >> 8) & 0xFF),
            UInt8(serial & 0xFF)
        ]
        while serialBytes.count > 1 && serialBytes[0] == 0 { serialBytes.removeFirst() }
        if (serialBytes[0] & 0x80) != 0 { serialBytes.insert(0, at: 0) }
        let serialTLV = ASN1Writer.tlv(tag: 0x02, value: Data(serialBytes))

        let issuerName = makeDN(cn: issuerCommonName ?? commonName, ou: issuerOU ?? organizationalUnit)
        let subjectName = makeDN(cn: commonName, ou: organizationalUnit)
        let validity = ASN1Writer.sequence([
            ASN1Writer.tlv(tag: 0x17, value: Data("250101000000Z".utf8)),
            ASN1Writer.tlv(tag: 0x17, value: Data("300101000000Z".utf8))
        ])

        var tbsItems = [version, serialTLV, ecdsaSHA256Alg, issuerName, validity, subjectName, spki]
        if let ocspURL {
            let accessDesc = ASN1Writer.sequence([
                ASN1Writer.tlv(tag: 0x06, value: Data([0x2B, 0x06, 0x01, 0x05, 0x05, 0x07, 0x30, 0x01])),
                ASN1Writer.tlv(tag: 0x86, value: Data(ocspURL.utf8))
            ])
            let aiaExt = ASN1Writer.sequence([
                ASN1Writer.tlv(tag: 0x06, value: Data([0x2B, 0x06, 0x01, 0x05, 0x05, 0x07, 0x01, 0x01])),
                ASN1Writer.tlv(tag: 0x04, value: ASN1Writer.sequence([accessDesc]))
            ])
            tbsItems.append(ASN1Writer.tlv(tag: 0xA3, value: ASN1Writer.sequence([aiaExt])))
        }

        let tbs = ASN1Writer.sequence(tbsItems)
        guard let sig = SecKeyCreateSignature(signerKey, .ecdsaSignatureMessageX962SHA256, tbs as CFData, nil) as Data? else {
            throw NSError(domain: "TestCert", code: -2)
        }
        return ASN1Writer.sequence([
            tbs,
            ecdsaSHA256Alg,
            ASN1Writer.tlv(tag: 0x03, value: Data([0x00]) + sig)
        ])
    }

    private static func makeDN(cn: String, ou: String) -> Data {
        let cnSet = ASN1Writer.tlv(tag: 0x31, value: ASN1Writer.sequence([
            ASN1Writer.tlv(tag: 0x06, value: Data([0x55, 0x04, 0x03])),
            ASN1Writer.tlv(tag: 0x0C, value: Data(cn.utf8))
        ]))
        let ouSet = ASN1Writer.tlv(tag: 0x31, value: ASN1Writer.sequence([
            ASN1Writer.tlv(tag: 0x06, value: Data([0x55, 0x04, 0x0B])),
            ASN1Writer.tlv(tag: 0x0C, value: Data(ou.utf8))
        ]))
        return ASN1Writer.sequence([cnSet, ouSet])
    }

    private static func makeSignedBasicOCSPResponseDER(
        leaf: X509CertificateSummary,
        issuer: X509CertificateSummary,
        signerKey: SecKey,
        revoked: Bool,
        issuerNameHashOverride: Data? = nil
    ) throws -> Data {
        let reqDER = OCSPRevocationChecker.buildOCSPRequestDER(leaf: leaf, issuer: issuer)
        let reqRoot = try ASN1Reader.readNode(from: reqDER)
        let tbsReq = try ASN1Reader.readChildren(of: reqRoot)[0]
        let reqList = try ASN1Reader.readChildren(of: tbsReq)[0]
        let firstReq = try ASN1Reader.readChildren(of: reqList)[0]
        let certIDNode = try ASN1Reader.readChildren(of: firstReq)[0]
        let certIDParts = try ASN1Reader.readChildren(of: certIDNode)
        guard certIDParts.count == 4 else {
            throw NSError(domain: "TestOCSP", code: -2)
        }
        let responseCertID: Data
        if let issuerNameHashOverride {
            responseCertID = ASN1Writer.sequence([
                certIDParts[0].fullTLV,
                ASN1Writer.tlv(tag: 0x04, value: issuerNameHashOverride),
                certIDParts[2].fullTLV,
                certIDParts[3].fullTLV
            ])
        } else {
            responseCertID = certIDNode.fullTLV
        }

        let certStatusTLV: Data
        if revoked {
            let revTime = ASN1Writer.tlv(tag: 0x18, value: Data("20260601120000Z".utf8))
            let revReason = ASN1Writer.tlv(tag: 0xA0, value: ASN1Writer.tlv(tag: 0x0A, value: Data([0x01])))
            certStatusTLV = ASN1Writer.tlv(tag: 0xA1, value: revTime + revReason)
        } else {
            certStatusTLV = ASN1Writer.tlv(tag: 0x80, value: Data())
        }

        let thisUpdate = ASN1Writer.tlv(tag: 0x18, value: Data("20261201000000Z".utf8))
        let singleResponse = ASN1Writer.sequence([responseCertID, certStatusTLV, thisUpdate])
        let responderID = ASN1Writer.tlv(tag: 0xA1, value: issuer.subjectDER)
        let producedAt = ASN1Writer.tlv(tag: 0x18, value: Data("20261201000000Z".utf8))
        let tbsResponseData = ASN1Writer.sequence([responderID, producedAt, ASN1Writer.sequence([singleResponse])])

        guard let sig = SecKeyCreateSignature(signerKey, .ecdsaSignatureMessageX962SHA256, tbsResponseData as CFData, nil) as Data? else {
            throw NSError(domain: "TestOCSP", code: -1)
        }
        let sigAlg = ASN1Writer.sequence([
            ASN1Writer.tlv(tag: 0x06, value: Data([0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x04, 0x03, 0x02]))
        ])
        let basicOCSP = ASN1Writer.sequence([
            tbsResponseData,
            sigAlg,
            ASN1Writer.tlv(tag: 0x03, value: Data([0x00]) + sig)
        ])
        let responseBytes = ASN1Writer.sequence([
            ASN1Writer.tlv(tag: 0x06, value: Data([0x2B, 0x06, 0x01, 0x05, 0x05, 0x07, 0x30, 0x01, 0x01])),
            ASN1Writer.tlv(tag: 0x04, value: basicOCSP)
        ])
        return ASN1Writer.sequence([
            ASN1Writer.tlv(tag: 0x0A, value: Data([0x00])),
            ASN1Writer.tlv(tag: 0xA0, value: responseBytes)
        ])
    }
}
