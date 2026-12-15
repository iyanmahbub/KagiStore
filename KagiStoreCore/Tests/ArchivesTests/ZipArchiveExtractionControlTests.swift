// Copyright (c) KagiStore. All rights reserved.

import Foundation
import XCTest
@testable import KagiStoreArchives

private final class ExtractionTestSignal: @unchecked Sendable {
    private let lock = NSLock()
    private let semaphore = DispatchSemaphore(value: 0)
    private var succeeded = false
    private var wasCancelled = false

    func finish(succeeded: Bool, wasCancelled: Bool = false) {
        lock.lock()
        self.succeeded = succeeded
        self.wasCancelled = wasCancelled
        lock.unlock()
        semaphore.signal()
    }

    func wait(timeout: TimeInterval = 2) -> Bool {
        semaphore.wait(timeout: .now() + timeout) == .success
    }

    var result: (succeeded: Bool, wasCancelled: Bool) {
        lock.lock()
        defer { lock.unlock() }
        return (succeeded, wasCancelled)
    }
}

final class ZipArchiveExtractionControlTests: XCTestCase {
    private func fixture() throws -> (URL, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("KagiExtractionControl-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let rootPath = root.path
        addTeardownBlock { try? FileManager.default.removeItem(at: URL(fileURLWithPath: rootPath)) }
        let archive = root.appendingPathComponent("entries.zip")
        let data = try ZipArchiveService.writeEntries([
            ZipArchiveService.Entry(path: "Payload/One.app/one", data: Data("one".utf8)),
            ZipArchiveService.Entry(path: "Payload/Two.app/two", data: Data("two".utf8))
        ])
        try data.write(to: archive)
        return (root, archive)
    }

    private func waitUntilPaused(
        _ control: ZipArchiveService.ExtractionControl,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let deadline = Date().addingTimeInterval(2)
        while !control.isWaitingForResume && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.001)
        }
        XCTAssertTrue(control.isWaitingForResume, "Extraction did not reach its paused entry boundary", file: file, line: line)
    }

    func testPauseRetainsProgressAndResumeContinuesAtNextEntry() throws {
        let (root, archive) = try fixture()
        let destination = root.appendingPathComponent("stage", isDirectory: true)
        let control = ZipArchiveService.ExtractionControl()
        let signal = ExtractionTestSignal()
        DispatchQueue.global().async {
            do {
                try ZipArchiveService.extractArchive(at: archive, to: destination, control: control) { count, _ in
                    if count == 1 { control.pause() }
                }
                signal.finish(succeeded: true)
            } catch {
                signal.finish(succeeded: false)
            }
        }
        waitUntilPaused(control)
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.appendingPathComponent("Payload/One.app/one").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.appendingPathComponent("Payload/Two.app/two").path))
        control.resume()
        XCTAssertTrue(signal.wait(), "Extraction did not resume and finish")
        XCTAssertTrue(signal.result.succeeded)
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.appendingPathComponent("Payload/Two.app/two").path))
    }

    func testCancelAtEntryBoundaryRemovesPartialStagingTree() throws {
        let (root, archive) = try fixture()
        let destination = root.appendingPathComponent("stage", isDirectory: true)
        let control = ZipArchiveService.ExtractionControl()
        let signal = ExtractionTestSignal()
        DispatchQueue.global().async {
            do {
                try ZipArchiveService.extractArchive(at: archive, to: destination, control: control) { count, _ in
                    if count == 1 { control.pause() }
                }
                signal.finish(succeeded: true)
            } catch is CancellationError {
                signal.finish(succeeded: false, wasCancelled: true)
            } catch {
                signal.finish(succeeded: false)
            }
        }
        waitUntilPaused(control)
        control.cancel()
        XCTAssertTrue(signal.wait(), "Cancelled extraction did not stop")
        XCTAssertTrue(signal.result.wasCancelled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }
}
