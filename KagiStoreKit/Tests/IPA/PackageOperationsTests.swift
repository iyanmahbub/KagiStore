//
//  PackageOperationsTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
@testable import KagiStoreKit

final class PackageOperationsTests: XCTestCase {
    func testManifestBuildsNestedBundleGraphAndFindsDuplicateIdentifiers() throws {
        let url = try makePackage(nested: [
            ("Payload/Demo.app/PlugIns/Share.appex", "com.example.demo", "Share", makeMachO()),
            ("Payload/Demo.app/Frameworks/Demo.framework", "com.example.demo", "Demo", makeMachO(fileType: 6)),
        ])
        defer { try? FileManager.default.removeItem(at: url) }

        let manifest = try PackageAnalysisService.manifest(for: url)

        XCTAssertEqual(manifest.bundles.count, 3)
        XCTAssertTrue(manifest.bundles.contains {
            $0.path == "Payload/Demo.app/PlugIns/Share.appex"
                && $0.parentPath == "Payload/Demo.app"
                && $0.kind == .appExtension
        })
        XCTAssertTrue(manifest.bundles.contains { $0.kind == .framework })
        XCTAssertTrue(manifest.findings.contains { $0.id.hasPrefix("duplicate-bundle-id-") })
        XCTAssertFalse(manifest.exportJSON.contains("application-identifier-value"))
    }

    func testManifestReportsProfileKeysWithoutTreatingPlainPlistAsAuthenticated() throws {
        let profile = try PropertyListSerialization.data(fromPropertyList: [
            "UUID": UUID().uuidString,
            "ExpirationDate": Date(timeIntervalSince1970: 2_000_000_000),
            "Entitlements": ["application-identifier": "TEAM123456.com.example.demo", "get-task-allow": true],
            "ApplicationIdentifierPrefix": ["TEAM123456"],
        ], format: .xml, options: 0)
        let url = try makePackage(profile: profile)
        defer { try? FileManager.default.removeItem(at: url) }

        let manifest = try PackageAnalysisService.manifest(for: url)
        let app = try XCTUnwrap(manifest.bundles.first { $0.kind == .app })

        XCTAssertEqual(app.profileState, .parsed)
        XCTAssertEqual(app.profileSignatureVerified, false)
        XCTAssertTrue(app.entitlementKeys.contains("application-identifier"))
        XCTAssertFalse(manifest.exportJSON.contains("TEAM123456.com.example.demo"))
    }

    func testDependencyGraphResolvesRunpathAndReportsArchitectureMismatch() throws {
        let appExecutable = makeMachO(
            load: "@rpath/libThing.dylib", runPath: "@loader_path/Frameworks")
        let wrongArchitectureLibrary = makeMachO(cpuType: 0x0100_0007, fileType: 6)
        let url = try makePackage(executable: appExecutable, dylibs: [
            ("Payload/Demo.app/Frameworks/libThing.dylib", wrongArchitectureLibrary),
        ])
        defer { try? FileManager.default.removeItem(at: url) }

        let manifest = try PackageAnalysisService.manifest(for: url)

        XCTAssertTrue(manifest.runPaths.contains {
            $0.imagePath == "Payload/Demo.app/Demo" && $0.path == "@loader_path/Frameworks"
        })
        XCTAssertTrue(manifest.dependencies.contains {
            $0.loadPath == "@rpath/libThing.dylib"
                && $0.resolution == .architectureMismatch
                && $0.resolvedPath == "Payload/Demo.app/Frameworks/libThing.dylib"
        })
    }

    func testExecutablePathResolutionUsesNearestNestedAppBundle() throws {
        let url = try makePackage(nested: [
            ("Payload/Demo.app/PlugIns/Share.appex", "com.example.share", "Share",
                makeMachO(load: "@executable_path/Frameworks/libShare.dylib")),
        ], dylibs: [
            ("Payload/Demo.app/PlugIns/Share.appex/Frameworks/libShare.dylib",
                makeMachO(fileType: 6)),
        ])
        defer { try? FileManager.default.removeItem(at: url) }

        let manifest = try PackageAnalysisService.manifest(for: url)
        XCTAssertTrue(manifest.dependencies.contains {
            $0.sourceImagePath == "Payload/Demo.app/PlugIns/Share.appex/Share"
                && $0.resolution == .bundled
                && $0.resolvedPath == "Payload/Demo.app/PlugIns/Share.appex/Frameworks/libShare.dylib"
        })
    }

    func testComparisonSeparatesWholePackageAndInspectedExecutableBytes() throws {
        let leftURL = try makePackage(version: "1.0", resource: "one")
        let rightURL = try makePackage(version: "2.0", resource: "two")
        defer {
            try? FileManager.default.removeItem(at: leftURL)
            try? FileManager.default.removeItem(at: rightURL)
        }
        let inspector = IPAInspectionService()
        let leftReport = try inspector.inspect(leftURL)
        let rightReport = try inspector.inspect(rightURL)
        let leftProvenance = LibraryEntry.SourceProvenance(
            feedID: URL(string: "https://one.example/feed.json")!,
            appRecordID: "com.example.demo", version: "1.0", linkID: "release-a")
        let rightProvenance = LibraryEntry.SourceProvenance(
            feedID: URL(string: "https://user:secret@two.example/feed.json?token=private")!,
            appRecordID: "com.example.demo", version: "2.0", linkID: "release-b")

        let comparison = try PackageComparisonService.compare(
            .init(report: leftReport, packageURL: leftURL, sourceProvenance: leftProvenance),
            .init(report: rightReport, packageURL: rightURL,
                provenance: "https://user:secret@two.example/feed.json?token=private",
                sourceProvenance: rightProvenance))

        XCTAssertFalse(comparison.packageBytesIdentical)
        XCTAssertEqual(
            comparison.executableComparison,
            .inspectedExecutableImagesMatchButPackageBytesDiffer)
        XCTAssertTrue(comparison.provenanceConflict)
        XCTAssertTrue(comparison.metadataDifferences.contains { $0.field == "Version" })
        XCTAssertFalse(comparison.exportJSON.contains("private"))
        XCTAssertFalse(comparison.exportJSON.contains("secret"))
    }

    func testComparisonFindsExecutableByteChangeAndRejectsStaleInspection() throws {
        let leftURL = try makePackage()
        let changedURL = try makePackage(executable: makeMachO(load: "/usr/lib/libchanged.dylib"))
        defer {
            try? FileManager.default.removeItem(at: leftURL)
            try? FileManager.default.removeItem(at: changedURL)
        }
        let inspector = IPAInspectionService()
        let leftReport = try inspector.inspect(leftURL)
        let changedReport = try inspector.inspect(changedURL)
        let comparison = try PackageComparisonService.compare(
            .init(report: leftReport, packageURL: leftURL),
            .init(report: changedReport, packageURL: changedURL))
        XCTAssertEqual(comparison.executableComparison, .inspectedExecutableImagesDiffer)
        XCTAssertEqual(comparison.changedExecutablePaths, ["Payload/Demo.app/Demo"])

        try Data("mutated after inspection".utf8).write(to: changedURL)
        XCTAssertThrowsError(try PackageComparisonService.compare(
            .init(report: leftReport, packageURL: leftURL),
            .init(report: changedReport, packageURL: changedURL))) { error in
                XCTAssertEqual(
                    error as? PackageComparisonService.ComparisonError,
                    .packageChangedSinceInspection)
            }
    }

    func testBatchValidationKeepsPerItemFailuresAndReportsCancellation() async throws {
        let valid = try makePackage()
        let invalid = FileManager.default.temporaryDirectory
            .appendingPathComponent("invalid-\(UUID().uuidString).ipa")
        try Data("not a ZIP".utf8).write(to: invalid)
        defer {
            try? FileManager.default.removeItem(at: valid)
            try? FileManager.default.removeItem(at: invalid)
        }
        let progress = await MainActor.run { PackageOperationsProgress() }
        let result = await PackageBatchValidationService.validate(
            [.init(id: "good", url: valid), .init(id: "bad", url: invalid)],
            onItemResult: { item, _, _ in progress.ids.append(item.id) })
        XCTAssertEqual(result.items.map(\.id), ["good", "bad"])
        XCTAssertEqual(result.items[0].status, .valid)
        XCTAssertEqual(result.items[1].status, .unavailable)
        let progressIDs = await MainActor.run { progress.ids }
        XCTAssertEqual(progressIDs, ["good", "bad"])

        let cancelled = Task { @MainActor in
            await PackageBatchValidationService.validate(
                [.init(id: "one", url: valid), .init(id: "two", url: invalid)],
                using: { _ in
                    try? await Task.sleep(for: .seconds(5))
                    return IPAPackageIntegrityValidator.Result(
                        status: .valid, findings: [], inspection: nil, archiveMembersVerified: true)
                })
        }
        cancelled.cancel()
        let cancelledResult = await cancelled.value
        XCTAssertTrue(cancelledResult.cancelled)
        XCTAssertTrue(cancelledResult.items.isEmpty)
        XCTAssertEqual(cancelledResult.remainingItemCount, 2)
    }

    func testHealthReportKeepsUnverifiedEvidenceUnknownAndDoesNotClaimRuntimeCompatibility() throws {
        let url = try makePackage()
        defer { try? FileManager.default.removeItem(at: url) }
        let report = try IPAInspectionService().inspect(url)
        let manifest = try PackageAnalysisService.manifest(for: url, report: report)
        let health = PackageHealthReport.assess(report: report, manifest: manifest)
        XCTAssertFalse(health.runtimeCompatibilityClaimed)
        XCTAssertEqual(health.checks.first(where: { $0.category == .archiveIntegrity })?.state, .unknown)
        XCTAssertTrue(health.exportJSON.contains("runtimeCompatibilityClaimed"))
    }

    private func makePackage(
        version: String = "1.0",
        executable: Data? = nil,
        resource: String = "stable",
        nested: [(String, String, String, Data?)] = [],
        dylibs: [(String, Data)] = [],
        profile: Data? = nil
    ) throws -> URL {
        var writer = ZipArchiveWriter()
        try writer.addFile(path: "Payload/Demo.app/Info.plist", data: try infoPlist(
            identifier: "com.example.demo", executable: "Demo", version: version))
        try writer.addFile(path: "Payload/Demo.app/Demo", data: executable ?? makeMachO())
        try writer.addFile(path: "Payload/Demo.app/Resources/readme.txt", data: Data(resource.utf8))
        if let profile {
            try writer.addFile(path: "Payload/Demo.app/embedded.mobileprovision", data: profile)
        }
        for (path, bytes) in dylibs { try writer.addFile(path: path, data: bytes) }
        for (path, identifier, executableName, bytes) in nested {
            try writer.addFile(path: path + "/Info.plist", data: try infoPlist(
                identifier: identifier, executable: executableName))
            if let bytes { try writer.addFile(path: path + "/" + executableName, data: bytes) }
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("package-operations-\(UUID().uuidString).ipa")
        try writer.serialized().write(to: url)
        return url
    }

    private func infoPlist(
        identifier: String, executable: String, version: String = "1.0"
    ) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: [
            "CFBundleIdentifier": identifier,
            "CFBundleDisplayName": identifier,
            "CFBundleExecutable": executable,
            "CFBundleShortVersionString": version,
            "CFBundleVersion": "1",
            "MinimumOSVersion": "17.0",
        ], format: .xml, options: 0)
    }

    /// Minimal bounded 64-bit Mach-O fixture with selected load commands.
    private func makeMachO(
        load: String? = nil,
        runPath: String? = nil,
        cpuType: UInt32 = 0x0100_000C,
        fileType: UInt32 = 2
    ) -> Data {
        var commands = Data()
        if let runPath {
            commands.appendLoadCommand(0x8000_001C, string: runPath, nameOffset: 12)
        }
        if let load {
            commands.appendLoadCommand(0x0000_000C, string: load, nameOffset: 24)
        }
        var data = Data([0xCF, 0xFA, 0xED, 0xFE])
        data.appendLittleEndian(cpuType)
        data.appendLittleEndian(0)
        data.appendLittleEndian(fileType)
        data.appendLittleEndian(UInt32((runPath == nil ? 0 : 1) + (load == nil ? 0 : 1)))
        data.appendLittleEndian(UInt32(commands.count))
        data.appendLittleEndian(0)
        data.appendLittleEndian(0)
        data.append(commands)
        return data
    }
}

@MainActor
private final class PackageOperationsProgress {
    var ids: [String] = []
}

private extension Data {
    mutating func appendLoadCommand(_ command: UInt32, string: String, nameOffset: UInt32) {
        var name = Data(string.utf8)
        name.append(0)
        let start = count
        let fixedSize = command == 0x0000_000C ? 24 : 12
        let size = ((fixedSize + name.count + 7) / 8) * 8
        appendLittleEndian(command)
        appendLittleEndian(UInt32(size))
        appendLittleEndian(nameOffset)
        if command == 0x0000_000C {
            appendLittleEndian(1) // timestamp
            appendLittleEndian(0x0001_0000) // current version
            appendLittleEndian(0) // compatibility version
        }
        append(name)
        while count - start < size { append(0) }
    }

    mutating func appendLittleEndian(_ value: UInt32) {
        var little = value.littleEndian
        Swift.withUnsafeBytes(of: &little) { append(contentsOf: $0) }
    }
}
