//
//  ProvisioningProfileImportSafetyTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
@testable import KagiStoreKit

final class ProvisioningProfileImportSafetyTests: XCTestCase {
    func testOversizedProfileIsRejectedBeforeParsing() {
        let bytes = Data(repeating: 0, count: ProvisioningProfile.maximumImportSize + 1)
        XCTAssertThrowsError(try ProvisioningProfile.parse(bytes)) { error in
            XCTAssertEqual(error as? ProvisioningProfile.ProfileError, .tooLarge)
        }
    }

    func testUnsignedPlistClaimsCannotAuthorizeACertificate() throws {
        let plist = try profilePayload(uuid: UUID().uuidString)
        let parsed = try ProvisioningProfile.parse(plist)
        XCTAssertFalse(parsed.signatureVerified)
        XCTAssertFalse(parsed.isValid())
        XCTAssertThrowsError(
            try DeveloperCertificateAuthorizer.authorizes(
                certificateDER: Data([1, 2, 3]), in: plist)
        ) { error in
            XCTAssertEqual(error as? ProvisioningProfile.ProfileError, .invalidSignature)
        }
        XCTAssertThrowsError(
            try DeveloperCertificateAuthorizer.teamIdentifiers(in: plist)
        ) { error in
            XCTAssertEqual(error as? ProvisioningProfile.ProfileError, .invalidSignature)
        }
    }

    func testCMSEnvelopeWithMissingSignerCannotAuthenticateProfilePayload() throws {
        let plist = try profilePayload(uuid: UUID().uuidString)
        let envelope = cmsEnvelope(payload: plist)

        XCTAssertEqual(try CMSExtractor.extractContent(envelope), plist)
        XCTAssertThrowsError(try ProvisioningProfile.parse(envelope)) { error in
            XCTAssertEqual(error as? ProvisioningProfile.ProfileError, .invalidSignature)
        }
    }

    func testProfileFileURLRejectsOversizedFileWithoutUnboundedRead() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oversized-\(UUID().uuidString).mobileprovision")
        try Data(repeating: 0, count: ProvisioningProfile.maximumImportSize + 1).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        XCTAssertThrowsError(try ProvisioningProfile.parse(contentsOf: url)) { error in
            XCTAssertEqual(error as? ProvisioningProfile.ProfileError, .tooLarge)
        }
    }

    func testProfileFileURLRejectsSymbolicLinks() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("profile-link-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let target = directory.appendingPathComponent("target.mobileprovision")
        let link = directory.appendingPathComponent("link.mobileprovision")
        try profilePayload(uuid: UUID().uuidString).write(to: target)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        XCTAssertThrowsError(try ProvisioningProfile.parse(contentsOf: link))
    }

    func testProfileUUIDMustBeSafeForItsStorageFilename() throws {
        let plist = try profilePayload(uuid: "../outside")
        XCTAssertThrowsError(try ProvisioningProfile.parse(plist)) { error in
            XCTAssertEqual(
                error as? ProvisioningProfile.ProfileError,
                .notAProfile("invalid UUID"))
        }
    }

    private func profilePayload(uuid: String) throws -> Data {
        try PropertyListSerialization.data(
            fromPropertyList: [
                "UUID": uuid,
                "ExpirationDate": Date().addingTimeInterval(86_400),
                "CreationDate": Date().addingTimeInterval(-86_400),
                "TeamIdentifier": ["TEAM123"],
                "DeveloperCertificates": [Data([1, 2, 3])],
                "Entitlements": [
                    "application-identifier": "TEAM123.com.example.app",
                    "team-identifier": "TEAM123",
                ],
            ],
            format: .binary,
            options: 0)
    }

    private func cmsEnvelope(payload: Data) -> Data {
        var octets = DERBuilder()
        octets.appendTLV(tag: 0x04, content: payload)
        let explicitContent = DERBuilder.wrapped(tag: 0xA0, content: octets.data)

        var encapsulated = DERBuilder()
        encapsulated.appendOID(CMSObjectIdentifier.data)
        encapsulated.append(explicitContent)

        var signedData = DERBuilder()
        signedData.appendInteger(UInt64(1))
        signedData.appendTLV(tag: 0x31, content: Data())
        signedData.append(DERBuilder.wrapped(tag: 0x30, content: encapsulated.data))
        signedData.appendTLV(tag: 0x31, content: Data())

        var contentInfo = DERBuilder()
        contentInfo.appendOID(CMSObjectIdentifier.signedData)
        contentInfo.append(DERBuilder.wrapped(
            tag: 0xA0,
            content: DERBuilder.wrapped(tag: 0x30, content: signedData.data)))
        return DERBuilder.wrapped(tag: 0x30, content: contentInfo.data)
    }
}
