// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreArchives
import Storage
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

    func testAuditsTIPAFileExtensionAsAReadableArchive() throws {
        let archiveURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("SignedArchiveAuditor-\(UUID().uuidString).tipa")
        defer { try? FileManager.default.removeItem(at: archiveURL) }
        try makeArchive(includeProfile: false, includeCodeResources: false).write(to: archiveURL)

        let report = try SignedArchiveAuditor().audit(archiveURL: archiveURL)

        XCTAssertEqual(report.bundleIdentifier, "com.example.reader")
        XCTAssertTrue(report.isStructurallyValid)
    }

    func testAuditsSparseArchiveLargerThanInMemoryLimitWithoutLoadingWholeFile() throws {
        let archiveURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("LargeSignedArchiveAuditor-\(UUID().uuidString).ipa")
        defer { try? FileManager.default.removeItem(at: archiveURL) }
        let smallArchive = try makeArchive(includeProfile: false, includeCodeResources: false)
        try writeSparsePrefixedArchive(
            smallArchive,
            to: archiveURL,
            prefixLength: Int64(ZipArchiveService.maximumInMemoryArchiveBytes + 4_096)
        )
        let archiveSize = try archiveURL.resourceValues(forKeys: [.fileSizeKey]).fileSize
        XCTAssertGreaterThan(try XCTUnwrap(archiveSize), ZipArchiveService.maximumInMemoryArchiveBytes)

        let report = try SignedArchiveAuditor().audit(archiveURL: archiveURL)

        XCTAssertEqual(report.bundleIdentifier, "com.example.reader")
        XCTAssertTrue(report.isStructurallyValid)
    }

    func testAuditsUppercaseIPAExtensionAndZIP64EndRecords() throws {
        let archiveURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("SignedArchiveAuditor-\(UUID().uuidString).IPA")
        defer { try? FileManager.default.removeItem(at: archiveURL) }
        let data = try ZipArchiveService.writeEntries(
            archiveEntries(includeProfile: false, includeCodeResources: false),
            format: .zip64
        )
        try data.write(to: archiveURL)
        let zipURL = archiveURL.deletingLastPathComponent()
            .appendingPathComponent("SignedArchiveAuditor-\(UUID().uuidString).ZIP")
        defer { try? FileManager.default.removeItem(at: zipURL) }
        try data.write(to: zipURL)

        let auditor = SignedArchiveAuditor()
        let ipaReport = try auditor.audit(archiveURL: archiveURL)
        let zipReport = try auditor.audit(archiveURL: zipURL)

        XCTAssertEqual(ipaReport.bundleIdentifier, "com.example.reader")
        XCTAssertEqual(zipReport.bundleIdentifier, "com.example.reader")
    }

    func testAuditsMaximumLengthEOCDCommentAndHarmlessDirectoryMetadata() throws {
        let entries = try archiveEntries(includeProfile: false, includeCodeResources: false) + [
            ZipArchiveService.Entry(path: "Payload/", data: Data(), isDirectory: true),
            ZipArchiveService.Entry(path: "Payload/Reader.app/", data: Data(), isDirectory: true),
            ZipArchiveService.Entry(path: "__MACOSX/._Reader", data: Data("metadata".utf8))
        ]
        var data = try ZipArchiveService.writeEntries(entries)
        let eocdOffset = data.count - 22
        var comment = [UInt8](repeating: 0x61, count: Int(UInt16.max))
        comment[100] = 0x50
        comment[101] = 0x4B
        comment[102] = 0x05
        comment[103] = 0x06
        data[eocdOffset + 20] = 0xFF
        data[eocdOffset + 21] = 0xFF
        data.append(contentsOf: comment)

        let report = try SignedArchiveAuditor().audit(data: data)

        XCTAssertEqual(report.bundleIdentifier, "com.example.reader")
    }

    func testAuditsEntriesUsingZIPDataDescriptors() throws {
        let archive = try makeArchive(includeProfile: false, includeCodeResources: false)
        let descriptorArchive = archiveWithDataDescriptors(archive)

        let report = try SignedArchiveAuditor().audit(data: descriptorArchive)

        XCTAssertEqual(report.bundleIdentifier, "com.example.reader")
    }

    func testAuditResolvesAStaleDocumentsContainerURL() throws {
        let documents = try XCTUnwrap(FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first)
        let relativePath = "SigningAuditorTests/\(UUID().uuidString).ipa"
        let currentURL = documents.appendingPathComponent(relativePath)
        defer { try? FileManager.default.removeItem(at: currentURL.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(
            at: currentURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try makeArchive(includeProfile: false, includeCodeResources: false).write(to: currentURL)
        let staleURL = URL(fileURLWithPath: "/var/mobile/Containers/Data/Application/old/Documents/\(relativePath)")

        let report = try SignedArchiveAuditor().audit(archiveURL: staleURL)

        XCTAssertEqual(report.bundleIdentifier, "com.example.reader")
    }

    func testUnreadableArchiveIncludesAndLogsPathSizeAndZIPFailureDetails() async throws {
        let archiveURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("Unreadable-\(UUID().uuidString).ipa")
        defer { try? FileManager.default.removeItem(at: archiveURL) }
        try Data("not a zip".utf8).write(to: archiveURL)
        let stream = await DiagnosticLogger.shared.stream(replayExisting: false)
        var iterator = stream.makeAsyncIterator()

        XCTAssertThrowsError(try SignedArchiveAuditor().audit(archiveURL: archiveURL)) { error in
            let detail = error.localizedDescription
            XCTAssertTrue(detail.contains(archiveURL.path))
            XCTAssertTrue(detail.contains("exists=true"))
            XCTAssertTrue(detail.contains("size=9 bytes"))
            XCTAssertTrue(detail.contains("ZIP archive parsing failed"))
            XCTAssertEqual(
                detail.components(separatedBy: "The selected file is not a readable IPA archive.").count - 1,
                1
            )
        }
        let event = await iterator.next()
        XCTAssertEqual(event?.operation, "signed-archive-audit")
        XCTAssertTrue(event?.technicalDetail?.contains("size=9 bytes") == true)
        XCTAssertTrue(event?.technicalDetail?.contains("ZIP archive parsing failed") == true)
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

    private func archiveWithDataDescriptors(_ archive: Data) -> Data {
        let bytes = [UInt8](archive)
        let endOffset = bytes.count - 22
        let directoryOffset = Int(readUInt32(bytes, offset: endOffset + 16))
        let entryCount = Int(readUInt16(bytes, offset: endOffset + 10))
        var local = Data()
        var cursor = 0
        for _ in 0..<entryCount {
            let nameLength = Int(readUInt16(bytes, offset: cursor + 26))
            let extraLength = Int(readUInt16(bytes, offset: cursor + 28))
            let compressedSize = Int(readUInt32(bytes, offset: cursor + 18))
            let uncompressedSize = Int(readUInt32(bytes, offset: cursor + 22))
            let crc = readUInt32(bytes, offset: cursor + 14)
            let payloadStart = cursor + 30 + nameLength + extraLength
            var localHeader = Array(bytes[cursor..<(cursor + 30 + nameLength + extraLength)])
            localHeader[6] |= 0x08
            localHeader.replaceSubrange(14...25, with: repeatElement(UInt8(0), count: 12))
            local.append(contentsOf: localHeader)
            local.append(contentsOf: bytes[payloadStart..<(payloadStart + compressedSize)])
            appendUInt32(&local, value: 0x08074B50)
            appendUInt32(&local, value: crc)
            appendUInt32(&local, value: UInt32(compressedSize))
            appendUInt32(&local, value: UInt32(uncompressedSize))
            cursor = payloadStart + compressedSize
        }
        var central = Array(bytes[directoryOffset..<endOffset])
        var centralCursor = 0
        // Each local record gains a descriptor, so update offsets by preceding entry count.
        for index in 0..<entryCount {
            let nameLength = Int(readUInt16(central, offset: centralCursor + 28))
            let extraLength = Int(readUInt16(central, offset: centralCursor + 30))
            let commentLength = Int(readUInt16(central, offset: centralCursor + 32))
            let oldLocalOffset = readUInt32(central, offset: centralCursor + 42)
            central[centralCursor + 8] |= 0x08
            let priorDescriptors = UInt32(index * 16)
            writeUInt32(&central, offset: centralCursor + 42, value: oldLocalOffset + priorDescriptors)
            centralCursor += 46 + nameLength + extraLength + commentLength
        }
        var result = [UInt8](local)
        result.append(contentsOf: central)
        result.append(contentsOf: bytes[endOffset..<bytes.count])
        let newEOCDOffset = local.count + central.count
        writeUInt32(&result, offset: newEOCDOffset + 16, value: UInt32(local.count))
        return Data(result)
    }

    private func appendUInt32(_ bytes: inout Data, value: UInt32) {
        for shift in stride(from: 0, through: 24, by: 8) {
            bytes.append(UInt8((value >> shift) & 0xFF))
        }
    }

    private func readUInt16(_ bytes: [UInt8], offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    private func readUInt32(_ bytes: [UInt8], offset: Int) -> UInt32 {
        UInt32(readUInt16(bytes, offset: offset)) | (UInt32(readUInt16(bytes, offset: offset + 2)) << 16)
    }

    private func writeUInt32(_ bytes: inout [UInt8], offset: Int, value: UInt32) {
        for shift in stride(from: 0, through: 24, by: 8) {
            bytes[offset + shift / 8] = UInt8((value >> shift) & 0xFF)
        }
    }

    private func writeSparsePrefixedArchive(_ archive: Data, to url: URL, prefixLength: Int64) throws {
        var bytes = [UInt8](archive)
        let eocdOffset = bytes.count - 22
        let originalDirectoryOffset = Int(readUInt32(bytes, offset: eocdOffset + 16))
        let entryCount = Int(readUInt16(bytes, offset: eocdOffset + 10))
        var cursor = originalDirectoryOffset
        for _ in 0..<entryCount {
            let nameLength = Int(readUInt16(bytes, offset: cursor + 28))
            let extraLength = Int(readUInt16(bytes, offset: cursor + 30))
            let commentLength = Int(readUInt16(bytes, offset: cursor + 32))
            let originalLocalOffset = readUInt32(bytes, offset: cursor + 42)
            writeUInt32(&bytes, offset: cursor + 42, value: originalLocalOffset + UInt32(prefixLength))
            cursor += 46 + nameLength + extraLength + commentLength
        }
        writeUInt32(
            &bytes,
            offset: eocdOffset + 16,
            value: UInt32(originalDirectoryOffset) + UInt32(prefixLength)
        )
        XCTAssertTrue(FileManager.default.createFile(atPath: url.path, contents: nil))
        let file = try FileHandle(forWritingTo: url)
        defer { try? file.close() }
        try file.truncate(atOffset: UInt64(prefixLength))
        try file.seek(toOffset: UInt64(prefixLength))
        try file.write(contentsOf: Data(bytes))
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

}
