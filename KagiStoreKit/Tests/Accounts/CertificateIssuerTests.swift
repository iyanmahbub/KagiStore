//
//  CertificateIssuerTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit
#if canImport(Security)
    import Security
#endif

final class CertificateIssuerTests: XCTestCase {
    func testCSRInfoUsesValidSubjectRDNsAndImplicitAttributes() throws {
        let spki = CertificateIssuer.subjectPublicKeyInfo(
            publicKeyBytes: Data([0x30, 0x00]))
        let info = CertificateIssuer.certificationRequestInfo(
            publicKeyDER: spki,
            commonName: "Apple Development",
            teamIdentifier: "TEAM123456")

        XCTAssertNotNil(info.range(of: Data([0x06, 0x03, 0x55, 0x04, 0x03])))
        XCTAssertNotNil(info.range(of: Data([0x06, 0x03, 0x55, 0x04, 0x0B])))
        XCTAssertNotNil(info.range(of: Data("Apple Development".utf8)))
        XCTAssertNotNil(info.range(of: Data("TEAM123456".utf8)))
        XCTAssertTrue(info.suffix(2).elementsEqual([0xA0, 0x00]))
    }

    func testCSRUsesDERBitStringForSignature() throws {
        let csr = CertificateIssuer.assembleCSR(
            info: Data([0x30, 0x00]),
            signature: Data([0xAA]))
        XCTAssertTrue(csr.suffix(4).elementsEqual([0x03, 0x02, 0x00, 0xAA]))
    }

    func testRSASubjectPublicKeyInfoContainsAlgorithmAndNullParameters() throws {
        let publicKey = Data([0x30, 0x00])
        let spki = CertificateIssuer.subjectPublicKeyInfo(publicKeyBytes: publicKey)

        XCTAssertEqual(spki.first, 0x30)
        XCTAssertNotNil(spki.range(of: Data([0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01])))
        XCTAssertNotNil(spki.range(of: Data([0x05, 0x00])))
        XCTAssertTrue(spki.suffix(publicKey.count).elementsEqual(publicKey))
    }

    func testCSRPEMEnvelopeIsSuitableForPortalSubmission() throws {
        let request = CertificateIssuer.PendingRequest(
            csrDER: Data([0x30, 0x00]),
            commonName: "Apple Development",
            teamIdentifier: "TEAM123456",
            keychainApplicationTag: Data("test-key".utf8))
        let pem = try XCTUnwrap(
            String(data: CertificateIssuer.pemEncodedRequest(request), encoding: .utf8))
        XCTAssertTrue(pem.hasPrefix("-----BEGIN CERTIFICATE REQUEST-----\\n"))
        XCTAssertTrue(pem.contains("MAA="))
        XCTAssertTrue(pem.hasSuffix("-----END CERTIFICATE REQUEST-----\\n"))
    }

    #if canImport(Security)
        func testGeneratedCSRKeysHaveDistinctDeviceOnlyKeychainTags() throws {
            let first = try CertificateIssuer.makeRequest(
                commonName: "KagiStore Development",
                teamIdentifier: "TEAM123456")
            let second = try CertificateIssuer.makeRequest(
                commonName: "KagiStore Development",
                teamIdentifier: "TEAM123456")
            defer {
                try? KeychainPrivateKeyStore.deleteGeneratedRSAKey(
                    applicationTag: first.keychainApplicationTag)
                try? KeychainPrivateKeyStore.deleteGeneratedRSAKey(
                    applicationTag: second.keychainApplicationTag)
            }

            XCTAssertNotEqual(first.keychainApplicationTag, second.keychainApplicationTag)
            XCTAssertNotEqual(first.csrDER, second.csrDER)

            for request in [first, second] {
                let query: [String: Any] = [
                    kSecClass as String: kSecClassKey,
                    kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
                    kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
                    kSecAttrApplicationTag as String: request.keychainApplicationTag,
                    kSecReturnAttributes as String: true,
                    kSecMatchLimit as String: kSecMatchLimitOne,
                ]
                var result: CFTypeRef?
                XCTAssertEqual(SecItemCopyMatching(query as CFDictionary, &result), errSecSuccess)
                let attributes = result as? [String: Any]
                XCTAssertEqual(
                    attributes?[kSecAttrAccessible as String] as? String,
                    kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)
                XCTAssertEqual(attributes?[kSecAttrKeySizeInBits as String] as? Int, 2048)
            }
        }
    #endif
}
