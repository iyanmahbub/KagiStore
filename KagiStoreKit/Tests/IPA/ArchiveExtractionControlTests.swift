//
//  ArchiveExtractionControlTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
@testable import KagiStoreKit

private final class ArchiveExtractionSignal: @unchecked Sendable {
    private let lock = NSLock()
    private let semaphore = DispatchSemaphore(value: 0)
    private var wasCancelled = false
    private var failure: String?

    func finish(error: Error?) {
        lock.lock()
        wasCancelled = error is CancellationError
        failure = error.map { String(describing: $0) }
        lock.unlock()
        semaphore.signal()
    }

    func wait(timeout: TimeInterval = 3) -> Bool {
        semaphore.wait(timeout: .now() + timeout) == .success
    }

    var result: (wasCancelled: Bool, failure: String?) {
        lock.lock()
        defer { lock.unlock() }
        return (wasCancelled, failure)
    }
}

final class ArchiveExtractionControlTests: XCTestCase {
    private func fixture() throws -> (URL, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("archive-control-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let archive = root.appendingPathComponent("fixture.zip")
        var writer = ZipArchiveWriter()
        try writer.addFile(path: "Payload/One.app/one", data: Data("one".utf8))
        try writer.addFile(path: "Payload/Two.app/two", data: Data("two".utf8))
        try writer.serialized().write(to: archive)
        return (root, archive)
    }

    private func waitUntilPaused(
        _ control: ArchiveExtractionControl,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let deadline = Date().addingTimeInterval(3)
        while !control.isWaitingForResume && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.001)
        }
        XCTAssertTrue(
            control.isWaitingForResume,
            "Extraction did not reach its paused entry boundary", file: file, line: line)
    }

    func testPausePreservesCompletedEntryAndResumeFinishes() throws {
        let (root, archive) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let destination = root.appendingPathComponent("stage", isDirectory: true)
        let control = ArchiveExtractionControl()
        let signal = ArchiveExtractionSignal()

        DispatchQueue.global().async {
            do {
                let reader = try ZipArchiveReader(contentsOf: archive)
                try reader.extract(
                    prefix: "Payload/", to: destination, control: control,
                    onEntryProgress: { completed, _ in
                        if completed == 1 { control.pause() }
                    })
                signal.finish(error: nil)
            } catch {
                signal.finish(error: error)
            }
        }

        waitUntilPaused(control)
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: destination.appendingPathComponent("One.app/one").path))
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: destination.appendingPathComponent("Two.app/two").path))
        control.resume()
        XCTAssertTrue(signal.wait(), "Extraction did not resume")
        XCTAssertNil(signal.result.failure)
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: destination.appendingPathComponent("Two.app/two").path))
    }

    func testCancelAtPausedBoundaryRemovesPartialStagingTree() throws {
        let (root, archive) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let destination = root.appendingPathComponent("stage", isDirectory: true)
        let control = ArchiveExtractionControl()
        let signal = ArchiveExtractionSignal()

        DispatchQueue.global().async {
            do {
                let reader = try ZipArchiveReader(contentsOf: archive)
                try reader.extract(
                    prefix: "Payload/", to: destination, control: control,
                    onEntryProgress: { completed, _ in
                        if completed == 1 { control.pause() }
                    })
                signal.finish(error: nil)
            } catch {
                signal.finish(error: error)
            }
        }

        waitUntilPaused(control)
        control.cancel()
        XCTAssertTrue(signal.wait(), "Cancelled extraction did not stop")
        XCTAssertTrue(signal.result.wasCancelled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }
}
