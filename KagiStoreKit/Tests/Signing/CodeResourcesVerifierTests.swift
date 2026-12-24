//
//  CodeResourcesVerifierTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import CryptoKit
import Foundation
import XCTest
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif
@testable import KagiStoreKit

final class CodeResourcesVerifierTests: XCTestCase {
    func testGeneratedSealVerifiesAgainstStagedArchive() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.addResource("Assets/data.bin", bytes: Data([0, 1, 2, 255]))
        try FileManager.default.createSymbolicLink(
            at: fixture.app.appendingPathComponent("Assets/alias.bin"),
            withDestinationURL: URL(fileURLWithPath: "data.bin"))
        try fixture.sealMainBundle()
        let archive = try fixture.stagedArchive()
        XCTAssertNoThrow(try CodeResourcesVerifier.verify(archive: archive))
    }

    func testVerifierRejectsModifiedMissingAndUnexpectedResources() throws {
        do {
            let fixture = try Fixture()
            defer { fixture.remove() }
            try fixture.addResource("Assets/data.bin", bytes: Data("before".utf8))
            try fixture.sealMainBundle()
            try Data("changed".utf8).write(to: fixture.app.appendingPathComponent("Assets/data.bin"))
            XCTAssertThrowsError(try CodeResourcesVerifier.verify(archive: fixture.stagedArchive()))
        }
        do {
            let fixture = try Fixture()
            defer { fixture.remove() }
            try fixture.addResource("Assets/data.bin", bytes: Data("sealed".utf8))
            try fixture.sealMainBundle()
            try FileManager.default.removeItem(at: fixture.app.appendingPathComponent("Assets/data.bin"))
            XCTAssertThrowsError(try CodeResourcesVerifier.verify(archive: fixture.stagedArchive()))
        }
        do {
            let fixture = try Fixture()
            defer { fixture.remove() }
            try fixture.sealMainBundle()
            try fixture.addResource("unexpected.dat", bytes: Data("new".utf8))
            XCTAssertThrowsError(try CodeResourcesVerifier.verify(archive: fixture.stagedArchive()))
        }
    }

    func testNestedFrameworkIsSealedBeforeContainingApplication() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let framework = fixture.app.appendingPathComponent("Frameworks/Kit.framework", isDirectory: true)
        try FileManager.default.createDirectory(at: framework, withIntermediateDirectories: true)
        try fixture.writeBundleInfo(at: framework, executable: "Kit", identifier: "com.example.kit")
        try Data("framework executable".utf8).write(to: framework.appendingPathComponent("Kit"))
        try Data("framework resource".utf8).write(to: framework.appendingPathComponent("data.txt"))
        try fixture.writeSeal(at: framework, executable: "Kit")
        try fixture.sealMainBundle()
        XCTAssertNoThrow(try CodeResourcesVerifier.verify(archive: fixture.stagedArchive()))
        try Data("tampered framework resource".utf8)
            .write(to: framework.appendingPathComponent("data.txt"))
        XCTAssertThrowsError(try CodeResourcesVerifier.verify(archive: fixture.stagedArchive()))
    }

    func testVerifierRejectsInvalidManifestPathAndEscapingSymlink() throws {
        do {
            let fixture = try Fixture()
            defer { fixture.remove() }
            try fixture.sealMainBundle()
            let manifestURL = fixture.app.appendingPathComponent("_CodeSignature/CodeResources")
            var manifest = try XCTUnwrap(
                PropertyListSerialization.propertyList(
                    from: Data(contentsOf: manifestURL), options: [], format: nil)
                    as? [String: Any])
            var files2 = try XCTUnwrap(manifest["files2"] as? [String: Any])
            files2["../outside"] = ["symlink": "../../outside"]
            manifest["files2"] = files2
            let badManifest = try PropertyListSerialization.data(
                fromPropertyList: manifest, format: .xml, options: 0)
            try badManifest.write(to: manifestURL)
            XCTAssertThrowsError(try CodeResourcesVerifier.verify(archive: fixture.stagedArchive()))
        }
        do {
            let fixture = try Fixture()
            defer { fixture.remove() }
            try fixture.addResource("asset", bytes: Data("payload".utf8))
            try FileManager.default.createSymbolicLink(
                at: fixture.app.appendingPathComponent("escape"),
                withDestinationURL: URL(fileURLWithPath: "/etc/passwd"))
            XCTAssertThrowsError(try CodeResourcesBuilder.build(
                bundleDirectory: fixture.app, mainExecutableName: "Demo"))
        }
    }

    func testVerifierLeavesItsSourceArchiveUnchanged() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.addResource("asset", bytes: Data("source bytes".utf8))
        try fixture.sealMainBundle()
        let archive = try fixture.stagedArchive()
        let source = fixture.root.appendingPathComponent("staged.ipa")
        let before = Data(SHA256.hash(data: try Data(contentsOf: source)))
        try CodeResourcesVerifier.verify(archive: archive)
        let after = Data(SHA256.hash(data: try Data(contentsOf: source)))
        XCTAssertEqual(before, after)
    }

    func testVerifierObservesCancellation() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.sealMainBundle()
        let archive = try fixture.stagedArchive()
        XCTAssertThrowsError(try CodeResourcesVerifier.verify(
            archive: archive,
            cancellationCheck: { throw CancellationError() }))
    }

    func testBuilderRejectsSpecialFiles() throws {
        #if canImport(Darwin) || canImport(Glibc)
            let fixture = try Fixture()
            defer { fixture.remove() }
            let fifo = fixture.app.appendingPathComponent("special-pipe")
            XCTAssertEqual(fifo.path.withCString { mkfifo($0, mode_t(0o600)) }, 0)
            XCTAssertThrowsError(try CodeResourcesBuilder.build(
                bundleDirectory: fixture.app, mainExecutableName: "Demo"))
        #endif
    }

    func testBuilderObservesCancellationAndEntryLimits() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.addResource("one", bytes: Data([1]))
        XCTAssertThrowsError(try CodeResourcesBuilder.build(
            bundleDirectory: fixture.app,
            mainExecutableName: "Demo",
            limits: .init(maximumEntries: 1, maximumFileBytes: 8, maximumTotalBytes: 8)))
        var checks = 0
        XCTAssertThrowsError(try CodeResourcesBuilder.build(
            bundleDirectory: fixture.app,
            mainExecutableName: "Demo",
            cancellationCheck: {
                checks += 1
                if checks == 2 { throw CancellationError() }
            }))
    }

    private struct Fixture {
        let root: URL
        let app: URL

        init() throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("CodeResourcesVerifier-\(UUID().uuidString)", isDirectory: true)
            app = root.appendingPathComponent("Payload/Demo.app", isDirectory: true)
            try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
            try writeBundleInfo(at: app, executable: "Demo", identifier: "com.example.demo")
            try Data("main executable".utf8).write(to: app.appendingPathComponent("Demo"))
        }

        func writeBundleInfo(at directory: URL, executable: String, identifier: String) throws {
            let contents: [String: Any] = [
                "CFBundleIdentifier": identifier,
                "CFBundleExecutable": executable,
            ]
            let data = try PropertyListSerialization.data(
                fromPropertyList: contents, format: .xml, options: 0)
            try data.write(to: directory.appendingPathComponent("Info.plist"))
        }

        func addResource(_ path: String, bytes: Data) throws {
            let url = app.appendingPathComponent(path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try bytes.write(to: url)
        }

        func writeSeal(at directory: URL, executable: String) throws {
            let seal = try CodeResourcesBuilder.build(
                bundleDirectory: directory, mainExecutableName: executable)
            let signature = directory.appendingPathComponent("_CodeSignature", isDirectory: true)
            try FileManager.default.createDirectory(at: signature, withIntermediateDirectories: true)
            try seal.write(to: signature.appendingPathComponent("CodeResources"))
        }

        func sealMainBundle() throws {
            try writeSeal(at: app, executable: "Demo")
        }

        func stagedArchive() throws -> FileBackedZipArchiveReader {
            var writer = ZipArchiveWriter()
            try writer.addDirectory(root)
            let url = root.deletingLastPathComponent()
                .appendingPathComponent("CodeResourcesVerifier-\(UUID().uuidString).ipa")
            try writer.write(to: url)
            defer { try? FileManager.default.removeItem(at: url) }
            // The reader retains its own file handle only for bounded reads; a
            // stable copy is required for the verification's lifetime.
            let stable = root.appendingPathComponent("staged.ipa")
            try FileManager.default.copyItem(at: url, to: stable)
            return try FileBackedZipArchiveReader(contentsOf: stable)
        }

        func remove() {
            try? FileManager.default.removeItem(at: root)
        }
    }
}
