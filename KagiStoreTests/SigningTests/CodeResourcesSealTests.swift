//
//  CodeResourcesSealTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
import CryptoKit
@testable import KagiStoreKit

/// The `_CodeSignature/CodeResources` seal: what gets hashed, what gets
/// excluded, how symlinks and localizations are recorded, and that the
/// output is deterministic.
///
/// Re-expresses the code-resources sealing scenarios — every sealed file
/// present with the right digests, the executable and signature
/// directory excluded, symlinks recorded by target — against KagiStore's
/// `CodeResourcesBuilder`.
final class CodeResourcesSealTests: XCTestCase {
    private var bundle: URL!

    override func setUpWithError() throws {
        bundle = FileManager.default.temporaryDirectory
            .appendingPathComponent("SealTests-\(UUID().uuidString)")
            .appendingPathComponent("Demo.app")
        try FileManager.default.createDirectory(
            at: bundle, withIntermediateDirectories: true)

        try Data("plist-bytes".utf8).write(
            to: bundle.appendingPathComponent("Info.plist"))
        try Data("pkg-info".utf8).write(
            to: bundle.appendingPathComponent("PkgInfo"))
        try Data("executable-bytes".utf8).write(
            to: bundle.appendingPathComponent("Demo"))
        try Data("resource-bytes".utf8).write(
            to: bundle.appendingPathComponent("resource.txt"))
        try Data(repeating: 0x42, count: 4).write(
            to: bundle.appendingPathComponent(".DS_Store"))

        let base = bundle.appendingPathComponent("Base.lproj")
        let french = bundle.appendingPathComponent("fr.lproj")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: french, withIntermediateDirectories: true)
        try Data("base-strings".utf8).write(
            to: base.appendingPathComponent("Localizable.strings"))
        try Data("french-strings".utf8).write(
            to: french.appendingPathComponent("Localizable.strings"))
        try Data("version".utf8).write(
            to: french.appendingPathComponent("locversion.plist"))

        let signature = bundle.appendingPathComponent("_CodeSignature")
        try FileManager.default.createDirectory(at: signature, withIntermediateDirectories: true)
        try Data("stale".utf8).write(
            to: signature.appendingPathComponent("CodeResources"))

        try FileManager.default.createSymbolicLink(
            atPath: bundle.appendingPathComponent("alias.txt").path,
            withDestinationPath: "resource.txt")
    }

    override func tearDownWithError() throws {
        if let bundle {
            try? FileManager.default.removeItem(
                at: bundle.deletingLastPathComponent())
        }
    }

    private func seal() throws -> [String: Any] {
        let data = try CodeResourcesBuilder.build(
            bundleDirectory: bundle, mainExecutableName: "Demo")
        let plist = try PropertyListSerialization.propertyList(
            from: data, options: [], format: nil)
        return try XCTUnwrap(plist as? [String: Any])
    }

    // MARK: - Seal contents

    func testEverySealedFileIsPresentWithBothDigests() throws {
        let plist = try seal()
        let files = try XCTUnwrap(plist["files"] as? [String: Any])
        let files2 = try XCTUnwrap(plist["files2"] as? [String: Any])

        let resource = Data("resource-bytes".utf8)
        let sha1 = Data(Insecure.SHA1.hash(data: resource))
        let sha256 = Data(SHA256.hash(data: resource))

        XCTAssertEqual(files["resource.txt"] as? Data, sha1)
        let record = try XCTUnwrap(files2["resource.txt"] as? [String: Any])
        XCTAssertEqual(record["hash"] as? Data, sha1)
        XCTAssertEqual(record["hash2"] as? Data, sha256)
    }

    func testExecutableAndSignatureDirectoryAreExcluded() throws {
        let plist = try seal()
        let files = try XCTUnwrap(plist["files"] as? [String: Any])
        let files2 = try XCTUnwrap(plist["files2"] as? [String: Any])

        for key in [
            "Demo", "_CodeSignature/CodeResources", ".DS_Store",
            "fr.lproj/locversion.plist",
        ] {
            XCTAssertNil(files[key], "\(key) must not be sealed")
            XCTAssertNil(files2[key], "\(key) must not be sealed")
        }
        XCTAssertNotNil(files["Info.plist"], "Info.plist is sealed in files")
        XCTAssertNil(
            files2["Info.plist"],
            "Info.plist is covered by its slot, not files2")
        XCTAssertNil(files2["PkgInfo"], "PkgInfo follows the Info.plist rule")
    }

    func testSymlinkRecordsItsTargetInsteadOfAHash() throws {
        let plist = try seal()
        let files = try XCTUnwrap(plist["files"] as? [String: Any])
        let files2 = try XCTUnwrap(plist["files2"] as? [String: Any])

        XCTAssertNil(files["alias.txt"], "symlinks carry no SHA-1 entry")
        let record = try XCTUnwrap(files2["alias.txt"] as? [String: Any])
        XCTAssertEqual(record["symlink"] as? String, "resource.txt")
        XCTAssertNil(record["hash"])
    }

    func testLocalizationsOptionalExceptBase() throws {
        let plist = try seal()
        let files = try XCTUnwrap(plist["files"] as? [String: Any])
        let files2 = try XCTUnwrap(plist["files2"] as? [String: Any])

        XCTAssertNotNil(
            files["Base.lproj/Localizable.strings"] as? Data,
            "Base.lproj entries are mandatory")

        let optional = try XCTUnwrap(
            files["fr.lproj/Localizable.strings"] as? [String: Any])
        XCTAssertEqual(optional["optional"] as? Bool, true)
        let optional2 = try XCTUnwrap(
            files2["fr.lproj/Localizable.strings"] as? [String: Any])
        XCTAssertEqual(optional2["optional"] as? Bool, true)
        XCTAssertNotNil(optional2["hash2"])
    }

    func testRuleSetsOmitJunkAndLocVersion() throws {
        let plist = try seal()
        let rules = try XCTUnwrap(plist["rules"] as? [String: Any])
        let rules2 = try XCTUnwrap(plist["rules2"] as? [String: Any])

        let locRule = try XCTUnwrap(rules.keys.first { $0.contains("locversion") })
        let locValue = try XCTUnwrap(rules[locRule] as? [String: Any])
        XCTAssertEqual(locValue["omit"] as? Bool, true)

        let dsStoreRule = try XCTUnwrap(rules2.keys.first { $0.contains("DS_Store") })
        let dsStoreValue = try XCTUnwrap(rules2[dsStoreRule] as? [String: Any])
        XCTAssertEqual(dsStoreValue["omit"] as? Bool, true)
    }

    func testSealingIsDeterministic() throws {
        let first = try CodeResourcesBuilder.build(
            bundleDirectory: bundle, mainExecutableName: "Demo")
        let second = try CodeResourcesBuilder.build(
            bundleDirectory: bundle, mainExecutableName: "Demo")
        XCTAssertEqual(first, second, "the same tree must seal byte for byte")
    }

    func testChangingASealedFileChangesTheDigest() throws {
        let before = try seal()
        let beforeFiles = try XCTUnwrap(before["files"] as? [String: Any])
        let beforeDigest = try XCTUnwrap(beforeFiles["resource.txt"] as? Data)

        try Data("different-bytes".utf8).write(
            to: bundle.appendingPathComponent("resource.txt"))

        let after = try seal()
        let afterFiles = try XCTUnwrap(after["files"] as? [String: Any])
        let afterDigest = try XCTUnwrap(afterFiles["resource.txt"] as? Data)
        XCTAssertNotEqual(beforeDigest, afterDigest)
    }
}
