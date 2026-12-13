// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreArchives
import XCTest
@testable import Signing

final class SignedArchiveAuditorTests: XCTestCase {
    func testAuditsSignedIPAAndProvidesMainExecutableOnRequest() throws {
        let data = try makeArchive(includeProfile: true, includeCodeResources: true)
        let report = try SignedArchiveAuditor().audit(
            data: data,
            requireSignedArtifact: true,
            includeMainExecutable: true
        )

        XCTAssertEqual(report.bundleIdentifier, "com.example.reader")
        XCTAssertEqual(report.displayName, "Reader")
        XCTAssertTrue(report.hasProvisioningProfile)
        XCTAssertTrue(report.hasCodeResources)
        XCTAssertFalse(report.isFairPlayEncrypted ?? true)
        XCTAssertTrue(report.isStructurallyValid)
        XCTAssertTrue(report.isInstallReady)
        XCTAssertNotNil(report.mainExecutableData)
    }

    func testPreSignAuditAllowsMissingSigningMaterialButMarksItNotInstallReady() throws {
        let data = try makeArchive(includeProfile: false, includeCodeResources: false)
        let report = try SignedArchiveAuditor().audit(data: data)

        XCTAssertTrue(report.isStructurallyValid)
        XCTAssertFalse(report.isInstallReady)
        XCTAssertTrue(report.findings.contains { $0.code == .missingProvisioningProfile })
        XCTAssertTrue(report.findings.contains { $0.code == .missingCodeResources })
    }

    func testSignedAuditRejectsUnsafeAndDuplicateArchivePaths() throws {
        var entries = try archiveEntries(includeProfile: false, includeCodeResources: false)
        entries.append(ZipArchiveService.Entry(path: "../outside.txt", data: Data("x".utf8)))
        let traversalArchive = try ZipArchiveService.writeEntries(entries)
        XCTAssertThrowsError(try SignedArchiveAuditor().audit(data: traversalArchive)) { error in
            guard let auditError = error as? SignedArchiveAuditor.AuditError,
                  case .unsafeEntry = auditError else {
                return XCTFail("Expected an unsafe path error; received \(error).")
            }
        }

        entries.removeLast()
        entries.append(ZipArchiveService.Entry(path: "payload/reader.app/info.plist", data: Data("duplicate".utf8)))
        let duplicateArchive = try ZipArchiveService.writeEntries(entries)
        XCTAssertThrowsError(try SignedArchiveAuditor().audit(data: duplicateArchive)) { error in
            guard let auditError = error as? SignedArchiveAuditor.AuditError,
                  case .duplicateEntry = auditError else {
                return XCTFail("Expected a duplicate path error; received \(error).")
            }
        }
    }

    private func makeArchive(includeProfile: Bool, includeCodeResources: Bool) throws -> Data {
        try ZipArchiveService.writeEntries(
            archiveEntries(includeProfile: includeProfile, includeCodeResources: includeCodeResources)
        )
    }

    private func archiveEntries(
        includeProfile: Bool,
        includeCodeResources: Bool
    ) throws -> [ZipArchiveService.Entry] {
        let appPath = "Payload/Reader.app"
        let info = [
            "CFBundleIdentifier": "com.example.reader",
            "CFBundleDisplayName": "Reader",
            "CFBundleShortVersionString": "1.2.3",
            "CFBundleExecutable": "Reader"
        ]
        let infoData = try PropertyListSerialization.data(
            fromPropertyList: info,
            format: .xml,
            options: 0
        )
        var entries = [
            ZipArchiveService.Entry(path: "\(appPath)/Info.plist", data: infoData),
            ZipArchiveService.Entry(path: "\(appPath)/Reader", data: makeMachO())
        ]
        if includeProfile {
            let profile: [String: Any] = ["ExpirationDate": Date().addingTimeInterval(86_400 * 30)]
            let profileData = try PropertyListSerialization.data(
                fromPropertyList: profile,
                format: .xml,
                options: 0
            )
            entries.append(ZipArchiveService.Entry(path: "\(appPath)/embedded.mobileprovision", data: profileData))
        }
        if includeCodeResources {
            entries.append(ZipArchiveService.Entry(
                path: "\(appPath)/_CodeSignature/CodeResources",
                data: Data("signature resource".utf8)
            ))
        }
        return entries
    }

    private func makeMachO() -> Data {
        var bytes = [UInt8](repeating: 0, count: 512)
        writeUInt32(&bytes, offset: 0, value: 0xFEEDFACF)
        writeUInt32(&bytes, offset: 4, value: 0x0100000C)
        writeUInt32(&bytes, offset: 12, value: 2)
        return Data(bytes)
    }

    private func writeUInt32(_ bytes: inout [UInt8], offset: Int, value: UInt32) {
        for byte in 0..<4 {
            bytes[offset + byte] = UInt8((value >> (byte * 8)) & 0xFF)
        }
    }
}
