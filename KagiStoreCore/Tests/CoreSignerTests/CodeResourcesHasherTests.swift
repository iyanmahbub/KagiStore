// Copyright (c) KagiStore. All rights reserved.

import CoreSigner
import CryptoKit
import Foundation
import KagiStoreArchives
import XCTest

final class CodeResourcesHasherTests: XCTestCase {
    func testHashesKnownSHA256Vectors() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("KagiDigestVectors-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try Data().write(to: root.appendingPathComponent("empty"))
        try Data("abc".utf8).write(to: root.appendingPathComponent("message"))
        let results = try await CodeResourcesHasher.hashFiles(
            under: root,
            relativePaths: ["message", "empty"]
        )

        XCTAssertEqual(results.map(\.relativePath), ["empty", "message"])
        guard results.count == 2 else { return }
        XCTAssertEqual(
            results[0].sha256.map { String(format: "%02x", $0) }.joined(),
            "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        )
        XCTAssertEqual(
            results[1].sha256.map { String(format: "%02x", $0) }.joined(),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        )
    }

    func testHashesFilesConcurrentlyWithStableSortedResults() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("KagiCoreHash-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let files: [(String, Data)] = [
            ("b/second", Data(repeating: 0x42, count: 131_071)),
            ("a/first", Data("first payload".utf8)),
            ("third", Data(repeating: 0x7F, count: 17))
        ]
        for (path, data) in files {
            let url = path.split(separator: "/").reduce(root) {
                $0.appendingPathComponent(String($1))
            }
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: url)
        }

        let results = try await CodeResourcesHasher.hashFiles(
            under: root,
            relativePaths: files.map(\.0),
            maximumConcurrentFiles: 2
        )

        XCTAssertEqual(results.map(\.relativePath), ["a/first", "b/second", "third"])
        for result in results {
            let expected = Data(SHA256.hash(data: try XCTUnwrap(files.first { $0.0 == result.relativePath }?.1)))
            XCTAssertEqual(result.sha256, expected)
            XCTAssertEqual(result.base64, expected.base64EncodedString())
        }
    }

    func testIntegrityVerifierRejectsAnUnsignedMachOAfterResourceChecks() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("KagiCoreVerify-\(UUID().uuidString)", isDirectory: true)
        let app = root.appendingPathComponent("stage/Payload/Fixture.app", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(
            at: app.appendingPathComponent("_CodeSignature", isDirectory: true),
            withIntermediateDirectories: true
        )
        let info: [String: Any] = [
            "CFBundleIdentifier": "com.example.fixture",
            "CFBundleExecutable": "Fixture"
        ]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Info.plist"))
        try Data([0xcf, 0xfa, 0xed, 0xfe] + [UInt8](repeating: 0, count: 28))
            .write(to: app.appendingPathComponent("Fixture"))
        try PropertyListSerialization.data(
            fromPropertyList: ["files2": [String: Any]()],
            format: .xml,
            options: 0
        ).write(to: app.appendingPathComponent("_CodeSignature/CodeResources"))
        let ipa = root.appendingPathComponent("Fixture.ipa")
        try ZipArchiveService.createArchive(from: root.appendingPathComponent("stage"), to: ipa)

        do {
            try await CoreSigningIntegrityVerifier.verifyIPA(at: ipa)
            XCTFail("An unsigned executable passed the integrity verifier.")
        } catch {
            XCTAssertTrue(error is CoreSigningIntegrityVerifier.VerificationError)
        }
    }

    func testRejectsTraversalPathsBeforeStartingHashWorkers() async {
        let root = FileManager.default.temporaryDirectory
        do {
            _ = try await CodeResourcesHasher.hashFiles(under: root, relativePaths: ["../outside"])
            XCTFail("Traversal path was accepted.")
        } catch {
            XCTAssertTrue(error is CocoaError)
        }
    }
}
