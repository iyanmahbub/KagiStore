//
//  CMSObjectIdentifierTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

final class CMSObjectIdentifierTests: XCTestCase {
    func testOIDEncodingRoundTripsLargeFirstSubidentifier() throws {
        for oid in [
            "1.2.840.113549.1.7.1",
            "1.2.840.113549.1.7.2",
            "2.16.840.1.101.3.4.2.1",
            "2.5.4.3",
        ] {
            var builder = DERBuilder()
            builder.appendOID(oid)
            var reader = DERReader(data: builder.data)
            let element = try XCTUnwrap(reader.next())
            XCTAssertTrue(element.isOID, "Expected OID TLV for \(oid)")
            XCTAssertEqual(DERReader.oidString(element, in: builder.data), oid)
        }
    }

    func testSignerSignatureAlgorithmOIDMapsToItsDigestOID() {
        XCTAssertEqual(
            ProfileCMSVerifier.signatureDigestOID(for: "1.2.840.113549.1.1.5"),
            "1.3.14.3.2.26")
        XCTAssertEqual(
            ProfileCMSVerifier.signatureDigestOID(for: "1.2.840.113549.1.1.11"),
            "2.16.840.1.101.3.4.2.1")
        XCTAssertEqual(
            ProfileCMSVerifier.signatureDigestOID(for: "1.2.840.113549.1.1.12"),
            "2.16.840.1.101.3.4.2.2")
        XCTAssertEqual(
            ProfileCMSVerifier.signatureDigestOID(for: "1.2.840.113549.1.1.13"),
            "2.16.840.1.101.3.4.2.3")
        XCTAssertNil(ProfileCMSVerifier.signatureDigestOID(for: "1.2.840.113549.2.5"))
    }

    func testMalformedOIDDoesNotAppendAnElement() {
        for oid in ["1..2", ".1.2", "1.2.", "3.1", "1.40"] {
            var builder = DERBuilder()
            builder.appendOID(oid)
            XCTAssertTrue(builder.data.isEmpty, "Malformed OID should be rejected: \(oid)")
        }
    }

    func testOIDDecoderRejectsNoncanonicalTruncatedAndOverflowingSubidentifiers() throws {
        let malformedContents: [Data] = [
            Data([0x80, 0x2A]),
            Data([0x81]),
            Data(Array(repeating: UInt8(0x81), count: 10) + [UInt8(0x01)]),
        ]
        for content in malformedContents {
            var builder = DERBuilder()
            builder.appendTLV(tag: 0x06, content: content)
            var reader = DERReader(data: builder.data)
            let element = try XCTUnwrap(reader.next())
            XCTAssertEqual(DERReader.oidString(element, in: builder.data), "")
        }
    }

    func testExtractorAcceptsCanonicalSignedDataOIDAndPayload() throws {
        let payload = Data("plist-payload".utf8)
        let envelope = makeEnvelope(contentType: CMSObjectIdentifier.signedData, payload: payload)

        XCTAssertEqual(try CMSExtractor.extractContent(envelope), payload)
    }

    func testExtractorRejectsPreviouslyMisspelledSignedDataOID() throws {
        let envelope = makeEnvelope(contentType: "1.2.840.113549.7.2", payload: Data([0x30]))

        XCTAssertThrowsError(try CMSExtractor.extractContent(envelope)) { error in
            XCTAssertEqual(error as? CMSExtractor.CMSError, .notSignedData)
        }
    }

    private func makeEnvelope(contentType: String, payload: Data) -> Data {
        var payloadOctets = DERBuilder()
        payloadOctets.appendTLV(tag: 0x04, content: payload)
        let explicitPayload = DERBuilder.wrapped(tag: 0xA0, content: payloadOctets.data)

        var encapsulatedContentInfo = DERBuilder()
        encapsulatedContentInfo.appendOID(CMSObjectIdentifier.data)
        encapsulatedContentInfo.append(explicitPayload)

        var signedDataBody = DERBuilder()
        signedDataBody.appendInteger(UInt64(1))
        signedDataBody.appendTLV(tag: 0x31, content: Data())
        signedDataBody.append(DERBuilder.wrapped(tag: 0x30, content: encapsulatedContentInfo.data))
        let signedData = DERBuilder.wrapped(tag: 0x30, content: signedDataBody.data)
        let explicitSignedData = DERBuilder.wrapped(tag: 0xA0, content: signedData)

        var contentInfo = DERBuilder()
        contentInfo.appendOID(contentType)
        contentInfo.append(explicitSignedData)
        return DERBuilder.wrapped(tag: 0x30, content: contentInfo.data)
    }
}
