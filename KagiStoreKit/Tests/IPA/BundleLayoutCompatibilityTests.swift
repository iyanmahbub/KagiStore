//
//  BundleLayoutCompatibilityTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
@testable import KagiStoreKit

final class BundleLayoutCompatibilityTests: XCTestCase {
    func testRootContentsInfoPlistIsExplicitlyUnsupportedInBothPreflightPaths() throws {
        var writer = ZipArchiveWriter()
        try writer.addFile(
            path: "Contents/Info.plist",
            data: try infoPlist(identifier: "com.example.macos"))
        let archiveData = try writer.serialized()
        let archive = try ZipArchiveReader(data: archiveData)

        XCTAssertThrowsError(try IPAInspector().inspect(archive)) { error in
            XCTAssertEqual(
                error as? IPAInspector.InspectError,
                .unsupportedBundleLayout("Contents/Info.plist"))
        }
        XCTAssertThrowsError(try IPAInspector().inspect(archiveData)) { error in
            XCTAssertEqual(
                error as? IPAInspector.InspectError,
                .unsupportedBundleLayout("Contents/Info.plist"))
        }
        XCTAssertEqual(
            PreflightCheck.check(archive: archive),
            [.unsupportedBundleLayout("Contents/Info.plist")])

        let url = try writeArchive(archiveData)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertEqual(
            PreflightCheck.check(url: url),
            [.unsupportedBundleLayout("Contents/Info.plist")])
        XCTAssertThrowsError(try IPAInspector().inspect(contentsOf: url)) { error in
            XCTAssertEqual(
                error as? IPAInspector.InspectError,
                .unsupportedBundleLayout("Contents/Info.plist"))
        }
    }

    func testPrimaryAppContentsLayoutIsRejected() throws {
        var writer = ZipArchiveWriter()
        try writer.addFile(
            path: "Payload/Demo.app/Contents/Info.plist",
            data: try infoPlist(identifier: "com.example.macos"))
        let archive = try ZipArchiveReader(data: writer.serialized())

        XCTAssertThrowsError(try IPAInspector().inspect(archive)) { error in
            XCTAssertEqual(
                error as? IPAInspector.InspectError,
                .unsupportedBundleLayout("Payload/Demo.app/Contents/Info.plist"))
        }
        XCTAssertEqual(
            PreflightCheck.check(archive: archive),
            [.unsupportedBundleLayout("Payload/Demo.app/Contents/Info.plist")])
    }

    func testNestedContentsLayoutIsRejected() throws {
        var writer = try makeIOSPackage()
        try writer.addFile(
            path: "Payload/Demo.app/PlugIns/Widget.appex/Contents/Info.plist",
            data: try infoPlist(identifier: "com.example.app.widget"))
        let archive = try ZipArchiveReader(data: writer.serialized())

        XCTAssertThrowsError(try IPAInspector().inspect(archive)) { error in
            XCTAssertEqual(
                error as? IPAInspector.InspectError,
                .unsupportedBundleLayout(
                    "Payload/Demo.app/PlugIns/Widget.appex/Contents/Info.plist"))
        }
        XCTAssertEqual(
            PreflightCheck.check(archive: archive),
            [.unsupportedBundleLayout(
                "Payload/Demo.app/PlugIns/Widget.appex/Contents/Info.plist")])
    }

    func testMixedRootAndContentsInfoPlistsAreReportedTogether() throws {
        var writer = ZipArchiveWriter()
        try writer.addFile(
            path: "Payload/Demo.app/Info.plist",
            data: try infoPlist(identifier: "com.example.ios", executable: "Demo"))
        try writer.addFile(path: "Payload/Demo.app/Demo", data: Data("binary".utf8))
        try writer.addFile(
            path: "Payload/Demo.app/Contents/Info.plist",
            data: try infoPlist(identifier: "com.example.macos"))
        let archiveData = try writer.serialized()
        let archive = try ZipArchiveReader(data: archiveData)
        let diagnostic =
            "Payload/Demo.app/Info.plist and Payload/Demo.app/Contents/Info.plist"

        XCTAssertThrowsError(try IPAInspector().inspect(archive)) { error in
            XCTAssertEqual(
                error as? IPAInspector.InspectError,
                .unsupportedBundleLayout(diagnostic))
        }
        XCTAssertEqual(
            PreflightCheck.check(archive: archive), [.unsupportedBundleLayout(diagnostic)])

        let url = try writeArchive(archiveData)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertEqual(
            PreflightCheck.check(url: url), [.unsupportedBundleLayout(diagnostic)])
    }

    func testAmbiguousRootAppsAreRejectedInsteadOfSelectingAlphabetically() throws {
        var writer = ZipArchiveWriter()
        try writer.addFile(
            path: "Payload/Alpha.app/Info.plist",
            data: try infoPlist(identifier: "com.example.alpha"))
        try writer.addFile(
            path: "Payload/Beta.app/Info.plist",
            data: try infoPlist(identifier: "com.example.beta"))
        let archiveData = try writer.serialized()
        let archive = try ZipArchiveReader(data: archiveData)
        let diagnostic =
            "multiple root app bundles were found: Payload/Alpha.app/, Payload/Beta.app/"

        XCTAssertThrowsError(try IPAInspector().inspect(archive)) { error in
            XCTAssertEqual(
                error as? IPAInspector.InspectError,
                .unsupportedBundleLayout(diagnostic))
        }
        XCTAssertEqual(
            PreflightCheck.check(archive: archive),
            [.unsupportedBundleLayout(diagnostic)])

        let url = try writeArchive(archiveData)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertEqual(
            PreflightCheck.check(url: url), [.unsupportedBundleLayout(diagnostic)])
    }

    func testOrdinaryIOSRootLayoutRemainsSupported() throws {
        let writer = try makeIOSPackage()
        let archiveData = try writer.serialized()
        let archive = try ZipArchiveReader(data: archiveData)

        XCTAssertEqual(try IPAInspector().inspect(archive).bundleIdentifier, "com.example.app")
        XCTAssertEqual(PreflightCheck.check(archive: archive), [])
        let url = try writeArchive(archiveData)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertEqual(try IPAInspector().inspect(contentsOf: url).bundleIdentifier, "com.example.app")
        XCTAssertEqual(PreflightCheck.check(url: url), [])
    }

    private func makeIOSPackage() throws -> ZipArchiveWriter {
        var writer = ZipArchiveWriter()
        try writer.addFile(
            path: "Payload/Demo.app/Info.plist",
            data: try infoPlist(identifier: "com.example.app", executable: "Demo"))
        try writer.addFile(path: "Payload/Demo.app/Demo", data: Data("binary".utf8))
        return writer
    }

    private func infoPlist(
        identifier: String,
        executable: String? = nil
    ) throws -> Data {
        var values: [String: Any] = ["CFBundleIdentifier": identifier]
        if let executable { values["CFBundleExecutable"] = executable }
        return try PropertyListSerialization.data(
            fromPropertyList: values, format: .xml, options: 0)
    }

    private func writeArchive(_ data: Data) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("bundle-layout-\(UUID().uuidString).ipa")
        try data.write(to: url)
        return url
    }
}
