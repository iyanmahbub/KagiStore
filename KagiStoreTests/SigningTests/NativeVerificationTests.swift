//
//  NativeVerificationTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// Finished-package verification: the post-sign checks refuse a package
/// whose structure or embedded signatures do not add up — missing
/// profile, wrong identifier, unsigned or unreadable images — instead of
/// letting a damaged artifact through.
///
/// Re-expresses the native loader-policy and envelope scenarios as
/// KagiStore's `StructuralVerifier` + `SignatureVerifier` contract: the
/// envelope of every Mach-O-looking entry must be readable, fat
/// containers stay the file-level signer's concern, and a signature
/// slot that points past the end of the file is malformed. The deeper
/// chained-fixup / export-trie / dyld-bytecode validators from the
/// reference suite have no KagiStore equivalent (KagiStore re-signs, it
/// does not load); see the risk plan's M3 divergence notes.
final class NativeVerificationTests: XCTestCase {
    private var packageURL: URL!

    // MARK: - Fixtures

    private func le32(_ value: UInt32) -> Data {
        var le = value.littleEndian
        return withUnsafeBytes(of: &le) { Data($0) }
    }

    private func infoPlistData(identifier: String) throws -> Data {
        let plist: [String: Any] = [
            "CFBundleIdentifier": identifier,
            "CFBundleName": "Demo",
            "CFBundleDisplayName": "Demo",
            "CFBundleExecutable": "Demo",
            "CFBundleShortVersionString": "1.0",
            "CFBundleVersion": "42",
        ]
        return try PropertyListSerialization.data(
            fromPropertyList: plist, format: .xml, options: 0)
    }

    /// A thin 64-bit image; when `slot` is set it carries an
    /// `LC_CODE_SIGNATURE` command pointing at `dataoff`/`datasize`.
    private func thinImage(slot: (dataoff: UInt32, datasize: UInt32)? = nil) -> Data {
        var d = Data()
        d.append(le32(0xFEED_FACF))
        d.append(le32(0x0100_000C))
        d.append(le32(0))
        d.append(le32(2))
        d.append(le32(slot == nil ? 1 : 2))
        d.append(le32(slot == nil ? 72 : 88))
        d.append(le32(0))
        d.append(le32(0))
        d.append(le32(0x19))  // LC_SEGMENT_64
        d.append(le32(72))
        d.append(Data("__TEXT".utf8) + Data(repeating: 0, count: 10))
        d.append(le32(0)); d.append(le32(0))
        d.append(le32(104)); d.append(le32(0))
        d.append(le32(0)); d.append(le32(0))
        d.append(le32(104)); d.append(le32(0))
        d.append(le32(7))
        d.append(le32(5))
        d.append(le32(0))
        d.append(le32(0))
        if let slot {
            d.append(le32(0x1D))  // LC_CODE_SIGNATURE
            d.append(le32(16))
            d.append(le32(slot.dataoff))
            d.append(le32(slot.datasize))
        }
        return d
    }

    private func writePackage(
        includeProfile: Bool = true,
        identifier: String = "com.example.demo",
        image: Data? = nil
    ) throws {
        packageURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("Verify-\(UUID().uuidString).ipa")
        var writer = ZipArchiveWriter()
        try writer.addFile(
            path: "Payload/Demo.app/Info.plist",
            data: try infoPlistData(identifier: identifier))
        if includeProfile {
            try writer.addFile(
                path: "Payload/Demo.app/embedded.mobileprovision",
                data: Data("profile-bytes".utf8))
        }
        try writer.addFile(
            path: "Payload/Demo.app/Demo",
            data: image ?? thinImage(slot: (dataoff: 104, datasize: 32)))
        try writer.write(to: packageURL)
    }

    override func tearDownWithError() throws {
        if let packageURL {
            try? FileManager.default.removeItem(at: packageURL)
        }
        packageURL = nil
    }

    // MARK: - StructuralVerifier

    func testStructuralHappyPathAcceptsAWellFormedPackage() throws {
        try writePackage()
        XCTAssertNoThrow(
            try StructuralVerifier.verify(
                outputURL: packageURL,
                expectedIdentifier: "com.example.demo",
                expectedImageCount: 1))
    }

    func testStructuralRefusesIdentifierMismatch() throws {
        try writePackage()
        XCTAssertThrowsError(
            try StructuralVerifier.verify(
                outputURL: packageURL,
                expectedIdentifier: "com.other.app",
                expectedImageCount: 1)
        ) { error in
            XCTAssertEqual(
                error as? StoreError,
                .signingFailed(
                    "Post-sign verification mismatch: com.example.demo != com.other.app"))
        }
    }

    func testStructuralRefusesMissingProfile() throws {
        try writePackage(includeProfile: false)
        XCTAssertThrowsError(
            try StructuralVerifier.verify(
                outputURL: packageURL,
                expectedIdentifier: "com.example.demo",
                expectedImageCount: 1)
        ) { error in
            XCTAssertEqual(
                error as? StoreError,
                .signingFailed(
                    "Post-sign verification: embedded profile missing"))
        }
    }

    func testStructuralRefusesUnsignedImage() throws {
        try writePackage(image: thinImage(slot: nil))
        XCTAssertThrowsError(
            try StructuralVerifier.verify(
                outputURL: packageURL,
                expectedIdentifier: "com.example.demo",
                expectedImageCount: 1)
        ) { error in
            XCTAssertEqual(
                error as? StoreError,
                .signingFailed(
                    "Post-sign verification: unsigned image Payload/Demo.app/Demo"))
        }
    }

    func testStructuralRefusesImageCountShortfall() throws {
        try writePackage()
        XCTAssertThrowsError(
            try StructuralVerifier.verify(
                outputURL: packageURL,
                expectedIdentifier: "com.example.demo",
                expectedImageCount: 2)
        ) { error in
            XCTAssertEqual(
                error as? StoreError,
                .signingFailed(
                    "Post-sign verification: 1 signed images, expected 2"))
        }
    }

    // MARK: - SignatureVerifier

    func testVerifierRefusesImageWithoutASignatureSlot() throws {
        try writePackage(image: thinImage(slot: nil))
        XCTAssertThrowsError(
            try SignatureVerifier.verify(
                outputURL: packageURL, expectedCertificateDER: Data())
        ) {
            error in
            XCTAssertEqual(
                error as? SignatureVerifier.VerificationError,
                .missingSignature(path: "Payload/Demo.app/Demo"))
        }
    }

    func testVerifierRefusesSlotPointingPastEndOfFile() throws {
        // The command exists but its dataoff is far beyond the file:
        // a malformed superblob, never a silent pass.
        try writePackage(image: thinImage(slot: (dataoff: 9_999, datasize: 64)))
        XCTAssertThrowsError(
            try SignatureVerifier.verify(
                outputURL: packageURL, expectedCertificateDER: Data())
        ) {
            error in
            XCTAssertEqual(
                error as? SignatureVerifier.VerificationError,
                .malformedSuperblob(path: "Payload/Demo.app/Demo"))
        }
    }

    func testVerifierRefusesUnreadableMachOEnvelope() throws {
        // Mach-O magic with a torn header: the envelope cannot be read,
        // so the package must fail verification instead of skipping it.
        var torn = Data([0xCF, 0xFA, 0xED, 0xFE])
        torn.append(Data(repeating: 0x07, count: 40))
        try writePackage(image: torn)
        XCTAssertThrowsError(
            try SignatureVerifier.verify(
                outputURL: packageURL, expectedCertificateDER: Data())
        ) {
            error in
            XCTAssertEqual(
                error as? SignatureVerifier.VerificationError,
                .unreadableImage(path: "Payload/Demo.app/Demo"))
        }
    }

    func testStructuralAlsoRefusesUnreadableMachOEnvelope() throws {
        var torn = Data([0xCF, 0xFA, 0xED, 0xFE])
        torn.append(Data(repeating: 0x07, count: 40))
        try writePackage(image: torn)
        XCTAssertThrowsError(
            try StructuralVerifier.verify(
                outputURL: packageURL,
                expectedIdentifier: "com.example.demo",
                expectedImageCount: 0)
        ) { error in
            XCTAssertEqual(
                error as? StoreError,
                .signingFailed(
                    "Post-sign verification: unreadable image Payload/Demo.app/Demo"))
        }
    }

    func testFatContainersRemainTheFileLevelSignersDomain() throws {
        // A universal image is signed slice-by-slice before packaging;
        // the archive-level verifier leaves a well-formed fat container
        // alone rather than misreading it as a thin binary.
        let payload = thinImage(slot: nil)
        var fat = Data([0xCA, 0xFE, 0xBA, 0xBE])
        fat.append(contentsOf: [0, 0, 0, 1])  // one slice
        fat.append(contentsOf: [0x01, 0x00, 0x00, 0x0C])  // arm64
        fat.append(contentsOf: [0, 0, 0, 0])  // cpusubtype
        fat.append(contentsOf: [0, 0, 0, 48])  // offset
        fat.append(contentsOf: [
            0, 0, UInt8(payload.count >> 8),
            UInt8(payload.count & 0xFF),
        ])  // size
        fat.append(contentsOf: [0, 0, 0, 0])  // align
        fat.append(Data(repeating: 0, count: 48 - fat.count))
        fat.append(payload)
        try writePackage(image: fat)
        XCTAssertNoThrow(
            try SignatureVerifier.verify(
                outputURL: packageURL, expectedCertificateDER: Data()))
    }
}
