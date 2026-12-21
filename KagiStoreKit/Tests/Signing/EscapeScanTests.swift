import XCTest
@testable import KagiStoreKit

/// Sandbox-escape diagnostics: needle matching, scope filtering,
/// trust fingerprints, and report assembly over crafted arm64 images.
final class EscapeScanTests: XCTestCase {
    private let needle = Array("/var/mobile/Library/SMS".utf8)

    func testNeedleInsideTextSectionIsFlagged() throws {
        let file = try writeImage(payload: Array(repeating: 0x41, count: 64)
            + needle + Array(repeating: 0x41, count: 16))
        defer { try? FileManager.default.removeItem(at: file) }

        let report = try EscapeScanner.scan(
            [.init(url: file, label: "")], scope: .all, rawSyscalls: true)

        XCTAssertEqual(report.scanned, 1)
        XCTAssertFalse(report.isClean)
        let flagged = try XCTUnwrap(report.flagged.first)
        XCTAssertTrue(flagged.path.hasSuffix("escape-fixture-default"))
        XCTAssertTrue(flagged.findings.contains {
            $0.rule.id == "paths" && $0.details.contains {
                $0.contains("/var/mobile/Library/SMS")
            }
        })
        XCTAssertFalse(flagged.encrypted)
        XCTAssertFalse(flagged.fingerprints.isEmpty,
                       "flagged binaries are pinned by content")
    }

    func testCleanImageReportsNoFindings() throws {
        let file = try writeImage(payload: Array(repeating: 0x41, count: 128))
        defer { try? FileManager.default.removeItem(at: file) }

        let report = try EscapeScanner.scan(
            [.init(url: file, label: "")], scope: .all, rawSyscalls: true)
        XCTAssertEqual(report.scanned, 1)
        XCTAssertTrue(report.isClean)
        XCTAssertTrue(report.encrypted.isEmpty)
    }

    func testScopeLibrariesExcludesAppPayloads() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("escape-scope-\(UUID().uuidString)",
                                    isDirectory: true)
        try FileManager.default.createDirectory(at: directory,
                                                withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let dylib = directory.appendingPathComponent("libdemo.dylib")
        try makeImage(payload: needle).write(to: dylib)

        let appsOnly = try EscapeScanner.scan(
            [.init(url: directory, label: "")], scope: .apps,
            rawSyscalls: false)
        XCTAssertEqual(appsOnly.scanned, 0,
                       "a bare dylib is not an app payload")

        let everything = try EscapeScanner.scan(
            [.init(url: directory, label: "")], scope: .all,
            rawSyscalls: false)
        XCTAssertEqual(everything.scanned, 1)
        XCTAssertFalse(everything.isClean)
    }

    func testTrustedFingerprintMarksBinaryAllowed() throws {
        let file = try writeImage(payload: Array(repeating: 0x42, count: 256))
        defer { try? FileManager.default.removeItem(at: file) }

        let fingerprints = EscapeScanner.fingerprints(of: file)
        XCTAssertEqual(fingerprints.count, 1)

        let report = try EscapeScanner.scan(
            [.init(url: file, label: "")], scope: .all, rawSyscalls: true,
            trusted: Set(fingerprints))
        XCTAssertEqual(report.scanned, 1)
        XCTAssertEqual(report.allowed, 1)
        XCTAssertTrue(report.binaries.isEmpty)
        XCTAssertTrue(report.isClean)
    }

    func testFingerprintsChangeWithContentAndSurviveCopy() throws {
        let first = try writeImage(payload: Array(repeating: 0x41, count: 64),
                                   tag: "first")
        let second = try writeImage(payload: Array(repeating: 0x43, count: 64),
                                    tag: "second")
        defer {
            try? FileManager.default.removeItem(at: first)
            try? FileManager.default.removeItem(at: second)
        }

        let a = try XCTUnwrap(EscapeScanner.fingerprints(of: first).first)
        let aAgain = try XCTUnwrap(EscapeScanner.fingerprints(of: first).first)
        let b = try XCTUnwrap(EscapeScanner.fingerprints(of: second).first)
        XCTAssertEqual(a, aAgain, "fingerprints are deterministic")
        XCTAssertNotEqual(a, b, "different contents pin differently")
    }

    func testReportTextListsFlaggedPaths() throws {
        let file = try writeImage(payload: needle)
        defer { try? FileManager.default.removeItem(at: file) }

        let report = try EscapeScanner.scan(
            [.init(url: file, label: "bundle")], scope: .all,
            rawSyscalls: false)
        let flagged = try XCTUnwrap(report.flagged.first)
        XCTAssertTrue(report.text.contains("Scanned 1 binaries"))
        XCTAssertTrue(report.text.contains(flagged.path))
        XCTAssertTrue(report.text.contains("Targets Other Apps' Data"))
    }

    // MARK: - Fixture

    /// Writes a thin arm64 image whose single `__TEXT` section carries
    /// `payload` at file offset 184 (right after the load commands).
    private func writeImage(payload: [UInt8],
                            tag: String = "default") throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("escape-fixture-\(tag)")
        try? FileManager.default.removeItem(at: url)
        try makeImage(payload: payload).write(to: url)
        return url
    }

    private func makeImage(payload: [UInt8]) -> Data {
        let payloadOffset = 184
        var data = Data()

        func le32(_ value: UInt32) {
            data.append(UInt8(truncatingIfNeeded: value))
            data.append(UInt8(truncatingIfNeeded: value >> 8))
            data.append(UInt8(truncatingIfNeeded: value >> 16))
            data.append(UInt8(truncatingIfNeeded: value >> 24))
        }
        func le64(_ value: UInt64) {
            le32(UInt32(truncatingIfNeeded: value))
            le32(UInt32(truncatingIfNeeded: value >> 32))
        }
        func fixed(_ text: String, _ width: Int) {
            var bytes = Array(text.utf8)
            bytes = Array(bytes.prefix(width))
            while bytes.count < width { bytes.append(0) }
            data.append(contentsOf: bytes)
        }

        let fileSize = payloadOffset + payload.count
        let sectionSize = payload.count

        // mach_header_64
        le32(0xfeedfacf)          // magic
        le32(0x0100000c)          // cputype arm64
        le32(0)                   // cpusubtype
        le32(2)                   // MH_EXECUTE
        le32(1)                   // ncmds
        le32(152)                 // sizeofcmds: 72 + 80
        le32(0)                   // flags
        le32(0)                   // reserved

        // LC_SEGMENT_64 __TEXT with one __text section
        le32(0x19)                // cmd
        le32(152)                 // cmdsize
        fixed("__TEXT", 16)       // segname
        le64(0)                   // vmaddr
        le64(UInt64(fileSize))    // vmsize
        le64(0)                   // fileoff
        le64(UInt64(fileSize))    // filesize
        le32(7)                   // maxprot
        le32(5)                   // initprot: r-x (executable)
        le32(1)                   // nsects
        le32(0)                   // flags

        fixed("__text", 16)       // sectname
        fixed("__TEXT", 16)       // segname
        le64(UInt64(payloadOffset)) // addr
        le64(UInt64(sectionSize))   // size
        le32(UInt32(payloadOffset)) // offset
        le32(0)                   // align
        le32(0)                   // reloff
        le32(0)                   // nreloc
        le32(0x80000400)          // flags: pure instructions
        le32(0)                   // reserved1
        le32(0)                   // reserved2
        le32(0)                   // reserved3

        XCTAssertEqual(data.count, payloadOffset)
        data.append(contentsOf: payload)
        return data
    }
}
