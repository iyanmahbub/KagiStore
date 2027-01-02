//
//  PackageInjectorResourceBundleTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import Foundation
import XCTest
@testable import KagiStoreKit

final class PackageInjectorResourceBundleTests: XCTestCase {
    private func writeInfo(_ values: [String: Any], to directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try PropertyListSerialization.data(
            fromPropertyList: values, format: .xml, options: 0)
        try data.write(to: directory.appendingPathComponent("Info.plist"))
    }

    private func minimalARM64Executable() -> Data {
        var data = Data()
        for word: UInt32 in [
            0xFEED_FACF,  // MH_MAGIC_64
            0x0100_000C,  // CPU_TYPE_ARM64
            0,  // CPU_SUBTYPE_ARM64_ALL
            2,  // MH_EXECUTE
            0, 0, 0, 0,  // no load commands, flags, reserved
        ] {
            var littleEndian = word.littleEndian
            withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
        }
        return data
    }

    func testResourceOnlyBundleIsCopiedWithoutExecutableLoadCommand() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("KagiInjectorBundleTests-\(UUID().uuidString)", isDirectory: true)
        let app = root.appendingPathComponent("Example.app", isDirectory: true)
        let payload = root.appendingPathComponent("Sample.bundle", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try writeInfo(
            [
                "CFBundlePackageType": "APPL",
                "CFBundleExecutable": "Example",
                "CFBundleIdentifier": "app.example.target",
            ], to: app)
        try minimalARM64Executable().write(to: app.appendingPathComponent("Example"))
        try writeInfo(
            [
                "CFBundlePackageType": "BNDL",
                "CFBundleIdentifier": "app.example.resources",
                "CFBundleName": "Sample",
            ], to: payload)
        try Data("resource-data".utf8).write(to: payload.appendingPathComponent("Payload.dat"))

        let injector = PackageInjector()
        let review = try injector.review(payloads: [payload], into: app)
        XCTAssertTrue(review.canInject, "\(review.blockers)")
        XCTAssertTrue(review.payloadArchitectures.isEmpty)

        let changes = try injector.inject(payloads: [payload], into: app)
        XCTAssertEqual(changes, ["resource bundle: Sample.bundle"])
        let copied = app.appendingPathComponent("Frameworks/Sample.bundle/Payload.dat")
        XCTAssertEqual(try Data(contentsOf: copied), Data("resource-data".utf8))

        let main = try MachOImage(data: Data(contentsOf: app.appendingPathComponent("Example")))
        XCTAssertTrue(main.dylibLoadPaths.isEmpty)
    }

    func testResourceBundleWithInvalidPackageTypeIsRejected() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("KagiInjectorInvalidBundle-\(UUID().uuidString)", isDirectory: true)
        let app = root.appendingPathComponent("Example.app", isDirectory: true)
        let payload = root.appendingPathComponent("NotABundle.bundle", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try writeInfo(
            [
                "CFBundlePackageType": "APPL",
                "CFBundleExecutable": "Example",
                "CFBundleIdentifier": "app.example.target",
            ], to: app)
        try minimalARM64Executable().write(to: app.appendingPathComponent("Example"))
        try writeInfo(
            [
                "CFBundlePackageType": "APPL",
                "CFBundleIdentifier": "app.example.wrong",
            ], to: payload)

        XCTAssertThrowsError(try PackageInjector().review(payloads: [payload], into: app))
    }
}
