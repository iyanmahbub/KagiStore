//
//  ExportCollisionTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
import KagiStoreKit
@testable import KagiStore

private final class ExportRaceResults: @unchecked Sendable {
    private let lock = NSLock()
    private var storedDestinations: [URL] = []
    private var storedErrors: [String] = []

    func append(destination: URL) {
        lock.lock()
        storedDestinations.append(destination)
        lock.unlock()
    }

    func append(error: String) {
        lock.lock()
        storedErrors.append(error)
        lock.unlock()
    }

    func snapshot() -> (destinations: [URL], errors: [String]) {
        lock.lock()
        defer { lock.unlock() }
        return (storedDestinations, storedErrors)
    }
}

final class ExportCollisionTests: XCTestCase {
    func testExportsArePlacedInTheFilesVisibleDocumentsFolder() {
        let documents = URL(fileURLWithPath: "/sandbox/Documents", isDirectory: true)
        let exports = EnvironmentDelivery.exportsDirectory(documentsDirectory: documents)
        XCTAssertEqual(exports.lastPathComponent, "Exports")
        XCTAssertEqual(exports.deletingLastPathComponent(), documents)
    }

    func testExistingExportIsNeverSelectedAsTheNextDestination() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "ExportCollision-\(UUID().uuidString)",
                isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let existing = directory.appendingPathComponent("signed-app.ipa")
        let source = directory.appendingPathComponent("source.ipa")
        let priorBytes = Data("user export".utf8)
        let sourceBytes = Data("new verified export".utf8)
        try priorBytes.write(to: existing)
        try sourceBytes.write(to: source)

        let exported = try EnvironmentDelivery.exportAtomically(
            sourceURL: source, named: "signed-app.ipa", in: directory)

        XCTAssertEqual(exported.url.lastPathComponent, "signed-app-2.ipa")
        XCTAssertEqual(try Data(contentsOf: existing), priorBytes)
        XCTAssertEqual(try Data(contentsOf: exported.url), sourceBytes)
    }

    func testConcurrentExportsReserveDistinctNamesAndNeverOverwrite() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ExportRace-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let original = directory.appendingPathComponent("signed-app.ipa")
        let source = directory.appendingPathComponent("source.ipa")
        let priorBytes = Data("user-owned export".utf8)
        let signedBytes = Data(repeating: 0xA7, count: 32_768)
        try priorBytes.write(to: original)
        try signedBytes.write(to: source)

        let results = ExportRaceResults()
        DispatchQueue.concurrentPerform(iterations: 24) { _ in
            do {
                let result = try EnvironmentDelivery.exportAtomically(
                    sourceURL: source, named: "signed-app.ipa", in: directory)
                results.append(destination: result.url)
            } catch {
                results.append(error: error.localizedDescription)
            }
        }
        let snapshot = results.snapshot()

        XCTAssertTrue(snapshot.errors.isEmpty, snapshot.errors.joined(separator: " · "))
        XCTAssertEqual(snapshot.destinations.count, 24)
        XCTAssertEqual(Set(snapshot.destinations).count, 24)
        XCTAssertEqual(try Data(contentsOf: original), priorBytes)
        let expectedDigest = InstallPipeline.artifactSHA256(of: signedBytes)
        for destination in snapshot.destinations {
            XCTAssertEqual(try Data(contentsOf: destination), signedBytes)
            XCTAssertEqual(try InstallPipeline.artifactSHA256(at: destination), expectedDigest)
        }
        XCTAssertTrue(
            (try FileManager.default.contentsOfDirectory(atPath: directory.path))
                .allSatisfy { !$0.hasSuffix(".partial") })
    }

    func testExportNameCannotEscapeDestinationDirectory() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ExportPath-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("source.ipa")
        try Data("verified".utf8).write(to: source)

        let exported = try EnvironmentDelivery.exportAtomically(
            sourceURL: source, named: "../../elsewhere.ipa", in: directory)

        XCTAssertEqual(
            exported.url.deletingLastPathComponent().standardizedFileURL,
            directory.standardizedFileURL)
        XCTAssertEqual(exported.url.lastPathComponent, "elsewhere.ipa")
    }
}
