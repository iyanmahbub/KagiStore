// Copyright (c) KagiStore. All rights reserved.

import CoreSigner
import CryptoKit
import Foundation
import XCTest

final class CoreCodeResourcesBuilderTests: XCTestCase {
    func testBuildsDeterministicSHA1AndSHA256ResourceSeals() throws {
        let root = try temporaryBundle()
        try Data("payload".utf8).write(to: root.appendingPathComponent("resource.dat"))
        try Data([0xcf, 0xfa, 0xed, 0xfe] + [UInt8](repeating: 0, count: 20))
            .write(to: root.appendingPathComponent("AppExec"))
        try Data("metadata".utf8).write(to: root.appendingPathComponent("Info.plist"))
        let signatureDirectory = root.appendingPathComponent("_CodeSignature", isDirectory: true)
        try FileManager.default.createDirectory(at: signatureDirectory, withIntermediateDirectories: true)
        try Data("old seal".utf8).write(to: signatureDirectory.appendingPathComponent("CodeResources"))

        let builder = CoreCodeResourcesBuilder()
        let first = try builder.write(for: root, mainExecutableRelativePath: "AppExec")
        let second = try builder.build(for: root, mainExecutableRelativePath: "AppExec")
        let writtenManifest = try Data(contentsOf: signatureDirectory.appendingPathComponent("CodeResources"))
        let plist = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: first.propertyListData, options: [], format: nil)
                as? [String: Any]
        )
        let files2 = try XCTUnwrap(plist["files2"] as? [String: [String: String]])
        let entry = try XCTUnwrap(files2["resource.dat"])
        let expected = Data("payload".utf8)

        XCTAssertEqual(first.propertyListData, second.propertyListData)
        XCTAssertEqual(writtenManifest, first.propertyListData)
        XCTAssertEqual(first.sealedPaths, ["resource.dat"])
        XCTAssertEqual(entry["hash"], "data:\(Data(Insecure.SHA1.hash(data: expected)).base64EncodedString())")
        XCTAssertEqual(entry["hash2"], "data:\(Data(SHA256.hash(data: expected)).base64EncodedString())")
        XCTAssertFalse(files2.keys.contains("Info.plist"))
        XCTAssertFalse(files2.keys.contains("_CodeSignature/CodeResources"))
    }

    func testStripsBundleDirectoryFromRootExecutableOverride() throws {
        let root = try temporaryBundle()
        try Data([0xcf, 0xfa, 0xed, 0xfe] + [UInt8](repeating: 0, count: 20))
            .write(to: root.appendingPathComponent("AppExec"))
        try Data("payload".utf8).write(to: root.appendingPathComponent("resource.dat"))

        let result = try CoreCodeResourcesBuilder().build(
            for: root,
            mainExecutableRelativePath: "\(root.lastPathComponent)/AppExec"
        )

        XCTAssertEqual(result.sealedPaths, ["resource.dat"])
    }

    func testRefusesNestedCodeInsteadOfSealingItAsPlainFiles() throws {
        let root = try temporaryBundle()
        let nested = root.appendingPathComponent("PlugIns/Widget.appex", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data("executable".utf8).write(to: nested.appendingPathComponent("Widget"))

        XCTAssertThrowsError(try CoreCodeResourcesBuilder().build(for: root)) { error in
            XCTAssertEqual(
                error as? CoreCodeResourcesBuilder.BuildError,
                .nestedCodeRequiresChildFirstSigning("PlugIns/Widget.appex")
            )
        }
    }

    func testRefusesSymbolicLinksRatherThanFollowingThem() throws {
        let root = try temporaryBundle()
        let external = root.deletingLastPathComponent().appendingPathComponent("outside-\(UUID().uuidString)")
        try Data("outside".utf8).write(to: external)
        defer { try? FileManager.default.removeItem(at: external) }
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("linked-resource"),
            withDestinationURL: external
        )

        XCTAssertThrowsError(try CoreCodeResourcesBuilder().build(for: root)) { error in
            XCTAssertEqual(
                error as? CoreCodeResourcesBuilder.BuildError,
                .symbolicLinkUnsupported("linked-resource")
            )
        }
    }

    private func temporaryBundle() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("CoreResources-\(UUID().uuidString).app", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let path = url.path
        addTeardownBlock { try? FileManager.default.removeItem(atPath: path) }
        return url
    }
}
