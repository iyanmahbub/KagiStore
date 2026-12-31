//
//  SigningBatch1Tests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest

@testable import KagiStoreKit

/// Every executable in the package is planned, whatever it is called.
final class EmbeddedBinaryPlanTests: XCTestCase {
    func testAFrameworkBinaryWithoutAnExtensionIsAFrameworkBinary() {
        XCTAssertEqual(
            EmbeddedBinaryInventory.kind(forRelativePath: "Payload/App.app/Frameworks/XUL"),
            .frameworkBinary)
        XCTAssertEqual(
            EmbeddedBinaryInventory.kind(forRelativePath: "Payload/App.app/Frameworks/XUL.dylib"),
            .frameworkBinary)
        XCTAssertEqual(
            EmbeddedBinaryInventory.kind(
                forRelativePath: "Payload/App.app/Frameworks/Rust.bundle/Contents/MacOS/libx"),
            .bundleBinary)
    }

    func testAppAndExtensionExecutablesAreNamedAfterTheirBundle() {
        XCTAssertEqual(
            EmbeddedBinaryInventory.kind(forRelativePath: "Payload/App.app/App"), .mainExecutable)
        XCTAssertEqual(
            EmbeddedBinaryInventory.kind(
                forRelativePath: "Payload/App.app/PlugIns/Widget.appex/Widget"),
            .extensionExecutable)
        XCTAssertEqual(
            EmbeddedBinaryInventory.kind(
                forRelativePath: "Payload/App.app/PlugIns/Widget.appex/Helper.dylib"),
            .dylib)
    }

    func testHelpersInsideABundleArePlannedAsBundleBinaries() {
        XCTAssertEqual(
            EmbeddedBinaryInventory.kind(forRelativePath: "Payload/App.app/resigned.bin"),
            .bundleBinary)
        XCTAssertEqual(
            EmbeddedBinaryInventory.kind(forRelativePath: "Payload/App.app/lib/libz.3.dylib"), .dylib)
        XCTAssertEqual(
            EmbeddedBinaryInventory.kind(forRelativePath: "Payload/App.app/Library/z"),
            .bundleBinary)
        XCTAssertEqual(
            EmbeddedBinaryInventory.kind(forRelativePath: "Payload/tool"), .looseBinary)
    }

    func testOnlyBundleMainsAreBundleMains() {
        XCTAssertTrue(EmbeddedBinaryInventory.Kind.mainExecutable.isBundleMainExecutable)
        XCTAssertTrue(EmbeddedBinaryInventory.Kind.extensionExecutable.isBundleMainExecutable)
        XCTAssertFalse(EmbeddedBinaryInventory.Kind.frameworkBinary.isBundleMainExecutable)
        XCTAssertFalse(EmbeddedBinaryInventory.Kind.looseBinary.isBundleMainExecutable)
    }

    func testDeepestBinariesAreSignedFirst() {
        let inventory = EmbeddedBinaryInventory(binaries: [
            .init(path: "Payload/App.app/App", kind: .mainExecutable, isUniversal: false),
            .init(
                path: "Payload/App.app/Frameworks/X.framework/X", kind: .frameworkBinary,
                isUniversal: false),
            .init(
                path: "Payload/App.app/PlugIns/W.appex/W", kind: .extensionExecutable,
                isUniversal: true),
        ])
        XCTAssertEqual(
            inventory.signingOrder.map(\.path),
            [
                "Payload/App.app/PlugIns/W.appex/W",
                "Payload/App.app/Frameworks/X.framework/X",
                "Payload/App.app/App",
            ])
    }

    func testCoverageReportsAMissingImageRatherThanSucceeding() {
        let inventory = EmbeddedBinaryInventory(binaries: [
            .init(path: "Payload/App.app/App", kind: .mainExecutable, isUniversal: false),
            .init(
                path: "Payload/App.app/Frameworks/XUL", kind: .frameworkBinary, isUniversal: false),
        ])
        let partial = inventory.coverage(signedPaths: ["Payload/App.app/App"])
        XCTAssertFalse(partial.isComplete)
        XCTAssertEqual(partial.missing, ["Payload/App.app/Frameworks/XUL"])
        XCTAssertEqual(partial.planned, 2)
        XCTAssertEqual(partial.signed, 1)
        XCTAssertTrue(partial.summary.contains("not signed"), partial.summary)

        let complete = inventory.coverage(
            signedPaths: ["Payload/App.app/App", "Payload/App.app/Frameworks/XUL"])
        XCTAssertTrue(complete.isComplete)
    }

    func testAnImageSignedWithoutBeingPlannedIsReportedToo() {
        let inventory = EmbeddedBinaryInventory(binaries: [
            .init(path: "Payload/App.app/App", kind: .mainExecutable, isUniversal: false)
        ])
        let coverage = inventory.coverage(
            signedPaths: ["Payload/App.app/App", "Payload/App.app/Frameworks/X"])
        XCTAssertFalse(coverage.isComplete)
        XCTAssertEqual(coverage.unplanned, ["Payload/App.app/Frameworks/X"])
    }

    func testTextIsNotABinary() {
        XCTAssertEqual(
            EmbeddedBinaryInventory.classify(head: Data("<?xml version".utf8)), .notMachO)
        XCTAssertEqual(EmbeddedBinaryInventory.classify(head: Data()), .notMachO)
    }

    func testAThinLittleEndianMachOIsRecognised() {
        // 0xFEEDFACF stored little-endian, the ordinary 64-bit Mach-O magic.
        let head = Data([0xCF, 0xFA, 0xED, 0xFE, 0x0C, 0x00, 0x00, 0x01])
        XCTAssertEqual(EmbeddedBinaryInventory.classify(head: head), .machO(universal: false))
    }

    func testOnlyUnreadableContainersAreSkippedForAReason() {
        let inventory = EmbeddedBinaryInventory(
            binaries: [
                .init(path: "Payload/App.app/App", kind: .mainExecutable, isUniversal: false)
            ],
            skipped: [
                .init(path: "Payload/App.app/Info.plist", reason: .notMachO),
                .init(path: "Payload/App.app/Frameworks/Copy", reason: .unsupportedUniversalByteOrder),
            ])
        XCTAssertEqual(
            inventory.unplanned.map(\.path),
            ["Payload/App.app/Frameworks/Copy"],
            "a plist is expected; a universal image that cannot be rewritten is not")
    }
}

/// Both encryption schemes are recognised, and only one can be written.
final class PKCS12ArchiveFormatTests: XCTestCase {
    // OID value bytes (tag and length added by the helper).
    private let pbes2: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x05, 0x0D]
    private let pbeSHA1TripleDES: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x0C, 0x01, 0x03]
    private let pbeSHA1RC2: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x0C, 0x01, 0x06]
    private let aes256: [UInt8] = [0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x01, 0x2A]
    private let aes128: [UInt8] = [0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x01, 0x02]

    private func archive(_ oids: [[UInt8]]) -> Data {
        var body: [UInt8] = []
        for oid in oids {
            body += [0x06, UInt8(oid.count)] + oid
        }
        return Data([0x30, UInt8(body.count)] + body)
    }

    func testAModernArchiveIsReadAsPBES2AES256() throws {
        let inspection = try PKCS12ArchiveFormat.inspect(archive([pbes2, aes256]))
        XCTAssertEqual(inspection.scheme, .pbes2AES256)
        XCTAssertTrue(inspection.isReadable)
        XCTAssertTrue(inspection.scheme.requiresFallbackReader)
        XCTAssertEqual(inspection.container, .pkcs12)
        XCTAssertTrue(inspection.objectIdentifiers.contains("1.2.840.113549.1.5.13"))
    }

    func testALegacyArchiveIsReadAsTripleDES() throws {
        let inspection = try PKCS12ArchiveFormat.inspect(archive([pbeSHA1TripleDES]))
        XCTAssertEqual(inspection.scheme, .legacyTripleDES)
        XCTAssertFalse(inspection.scheme.requiresFallbackReader)
    }

    func testAES128AndRC2AreNamedSeparately() throws {
        XCTAssertEqual(
            try PKCS12ArchiveFormat.inspect(archive([pbes2, aes128])).scheme, .pbes2AES128)
        XCTAssertEqual(
            try PKCS12ArchiveFormat.inspect(archive([pbeSHA1RC2])).scheme, .legacyRC2)
        XCTAssertEqual(
            try PKCS12ArchiveFormat.inspect(archive([pbes2])).scheme, .pbes2Other)
    }

    func testAnArchiveWithNoKnownOIDsIsUnreadable() throws {
        let inspection = try PKCS12ArchiveFormat.inspect(archive([[0x2A, 0x03]]))
        XCTAssertEqual(inspection.scheme, .unknown)
        XCTAssertFalse(inspection.isReadable)
    }

    func testAnEmptyOrOversizedFileIsRefused() {
        XCTAssertThrowsError(try PKCS12ArchiveFormat.inspect(Data())) { error in
            XCTAssertEqual(error as? PKCS12ArchiveFormat.ReadError, .empty)
        }
        let huge = Data([0x30]) + Data(count: PKCS12ArchiveFormat.maximumSize)
        XCTAssertThrowsError(try PKCS12ArchiveFormat.inspect(huge)) { error in
            XCTAssertEqual(
                error as? PKCS12ArchiveFormat.ReadError,
                .tooLarge(PKCS12ArchiveFormat.maximumSize))
        }
    }

    func testAFileThatIsNotASequenceIsNotAnArchive() {
        XCTAssertThrowsError(try PKCS12ArchiveFormat.inspect(Data("hello".utf8))) { error in
            XCTAssertEqual(error as? PKCS12ArchiveFormat.ReadError, .notASequence)
        }
    }

    func testABscertAliasWithoutAPKCS12PayloadIsRefused() {
        XCTAssertThrowsError(
            try PKCS12ArchiveFormat.inspect(Data("hello".utf8), fileNameExtension: "bscert")
        ) { error in
            XCTAssertEqual(error as? PKCS12ArchiveFormat.ReadError, .aliasWithoutPKCS12)
        }
        XCTAssertEqual(
            try? PKCS12ArchiveFormat.inspect(
                archive([pbeSHA1TripleDES]), fileNameExtension: "BSCERT"
            ).container,
            .bscertAlias)
    }

    func testOnlyAES256CanBeWritten() {
        XCTAssertEqual(
            PKCS12ArchiveFormat.exportDecision(requested: .pbes2AES256).scheme, .pbes2AES256)
        XCTAssertTrue(PKCS12ArchiveFormat.canExport(.pbes2AES256))
        for scheme in [PKCS12ArchiveFormat.Scheme.legacyTripleDES, .legacyRC2, .pbes2AES128] {
            XCTAssertNil(PKCS12ArchiveFormat.exportDecision(requested: scheme).scheme, scheme.rawValue)
            XCTAssertFalse(PKCS12ArchiveFormat.canExport(scheme))
        }
        guard
            case .refuse(let scheme, let reason) = PKCS12ArchiveFormat.exportDecision(
                requested: .legacyTripleDES)
        else {
            return XCTFail("exporting 3DES must be refused")
        }
        XCTAssertEqual(scheme, .legacyTripleDES)
        XCTAssertTrue(reason.contains("AES-256"), reason)
    }

    func testEverySchemeHasADisplayName() {
        for scheme in PKCS12ArchiveFormat.Scheme.allCases {
            XCTAssertFalse(scheme.displayName.isEmpty, scheme.rawValue)
        }
    }
}
