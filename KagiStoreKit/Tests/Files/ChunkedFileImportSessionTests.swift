//
//  ChunkedFileImportSessionTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import Foundation
import XCTest
@testable import KagiStoreKit

final class ChunkedFileImportSessionTests: XCTestCase {
    private let chunkSize = 64 * 1024

    func testCopiesInChunksAndReportsMonotonicProgress() async throws {
        let root = try temporaryDirectory()
        let payload = Self.payload(byteCount: 3 * 1024 * 1024 + 517)
        let source = try write(payload, named: "Large.ipa", in: root)
        let staged = root.appendingPathComponent("staged", isDirectory: true)
        let recorder = ImportRecorder()
        let session = makeSession(source: source, staged: staged, recorder: recorder)

        let destination = try await session.run()

        XCTAssertEqual(try Data(contentsOf: destination), payload)
        XCTAssertTrue(destination.lastPathComponent.hasSuffix("-Large.ipa"))
        XCTAssertEqual(try stagedEntries(in: staged), [destination.lastPathComponent])
        let copied = recorder.copiedBytes
        XCTAssertEqual(copied.last, Int64(payload.count))
        XCTAssertEqual(copied, copied.sorted())
        XCTAssertGreaterThan(copied.count, 40)
        XCTAssertEqual(recorder.states, [.running, .completed])
        let finalState = await session.state
        XCTAssertEqual(finalState, .completed)
    }

    func testPausesAtAChunkBoundaryAndResumesToIdenticalBytes() async throws {
        let root = try temporaryDirectory()
        let payload = Self.payload(byteCount: 4 * 1024 * 1024)
        let source = try write(payload, named: "Pausable.ipa", in: root)
        let staged = root.appendingPathComponent("staged", isDirectory: true)
        let recorder = ImportRecorder(pauseAfter: 512 * 1024)
        let session = makeSession(source: source, staged: staged, recorder: recorder)
        recorder.attach(session)
        let task = Task { try await session.run() }

        try await waitUntil("the import to pause") { await session.state == .paused }

        let pausedAt = try XCTUnwrap(recorder.copiedBytes.last)
        XCTAssertGreaterThanOrEqual(pausedAt, 512 * 1024)
        XCTAssertLessThan(pausedAt, Int64(payload.count))
        XCTAssertEqual(pausedAt % Int64(chunkSize), 0)
        let pausedEntries = try stagedEntries(in: staged)
        XCTAssertEqual(pausedEntries.count, 1)
        XCTAssertTrue(pausedEntries.allSatisfy { $0.hasSuffix(".importing") })

        session.resume()
        let destination = try await task.value

        XCTAssertEqual(try Data(contentsOf: destination), payload)
        XCTAssertEqual(recorder.copiedBytes.last, Int64(payload.count))
        XCTAssertEqual(recorder.copiedBytes, recorder.copiedBytes.sorted())
        XCTAssertEqual(recorder.states, [.running, .paused, .running, .completed])
        XCTAssertEqual(try stagedEntries(in: staged), [destination.lastPathComponent])
    }

    func testCancelWhilePausedDiscardsThePartialCopy() async throws {
        let root = try temporaryDirectory()
        let source = try write(Self.payload(byteCount: 2 * 1024 * 1024), named: "Cancelled.ipa", in: root)
        let staged = root.appendingPathComponent("staged", isDirectory: true)
        let recorder = ImportRecorder(pauseAfter: 256 * 1024)
        let session = makeSession(source: source, staged: staged, recorder: recorder)
        recorder.attach(session)
        let task = Task { try await session.run() }
        try await waitUntil("the import to pause") { await session.state == .paused }

        session.cancel()

        do {
            _ = try await task.value
            XCTFail("A cancelled import must not produce a staged file.")
        } catch is CancellationError {
            // Expected.
        }
        let finalState = await session.state
        XCTAssertEqual(finalState, .cancelled)
        XCTAssertEqual(try stagedEntries(in: staged), [])
    }

    func testRestartsFromTheBeginningWhenTheSourceChangesWhilePaused() async throws {
        let root = try temporaryDirectory()
        let source = try write(Self.payload(byteCount: 3 * 1024 * 1024), named: "Changing.ipa", in: root)
        let staged = root.appendingPathComponent("staged", isDirectory: true)
        let recorder = ImportRecorder(pauseAfter: 512 * 1024)
        let session = makeSession(source: source, staged: staged, recorder: recorder)
        recorder.attach(session)
        let task = Task { try await session.run() }
        try await waitUntil("the import to pause") { await session.state == .paused }

        let replacement = Self.payload(byteCount: 2 * 1024 * 1024 + 11, seed: 9)
        try replacement.write(to: source)
        session.resume()
        let destination = try await task.value

        XCTAssertEqual(try Data(contentsOf: destination), replacement)
        XCTAssertEqual(recorder.copiedBytes.last, Int64(replacement.count))
    }

    func testEveryResumeContinuesFromTheSavedOffset() async throws {
        let root = try temporaryDirectory()
        let payload = Self.payload(byteCount: 2 * 1024 * 1024 + 29)
        let source = try write(payload, named: "PausedTwice.ipa", in: root)
        let staged = root.appendingPathComponent("staged", isDirectory: true)
        let pauseOffsets: [Int64] = [262_144, 1_048_576]
        let recorder = ImportRecorder(pausesAfter: pauseOffsets)
        let session = makeSession(source: source, staged: staged, recorder: recorder)
        recorder.attach(session)
        let task = Task { try await session.run() }

        try await waitUntil("the first pause") { recorder.pauseCount == 1 }
        session.resume()
        try await waitUntil("the second pause") { recorder.pauseCount == 2 }
        session.resume()
        let destination = try await task.value

        XCTAssertEqual(try Data(contentsOf: destination), payload)
        XCTAssertEqual(
            recorder.copiedBytes,
            recorder.copiedBytes.sorted(),
            "A resumed copy of an unchanged source must never start over from zero."
        )
    }

    func testRejectsOversizedSourcesWithoutLeavingStagingFiles() async throws {
        let root = try temporaryDirectory()
        let source = try write(Data(repeating: 0x5A, count: 32), named: "Oversized.ipa", in: root)
        let staged = root.appendingPathComponent("staged", isDirectory: true)
        let session = ChunkedFileImportSession(source: source, directory: staged, maximumSize: 8)

        do {
            _ = try await session.run()
            XCTFail("An oversized source must be rejected.")
        } catch let error as SecurityScopedFileCopier.CopyError {
            XCTAssertEqual(error, .exceedsMaximumSize)
        }
        let finalState = await session.state
        XCTAssertEqual(finalState, .failed)
        XCTAssertEqual(try stagedEntries(in: staged), [])
    }

    func testRejectsDirectoriesBecauseOnlyRegularFilesStreamInChunks() async throws {
        let root = try temporaryDirectory()
        let folder = root.appendingPathComponent("Folder.ipa", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let staged = root.appendingPathComponent("staged", isDirectory: true)
        let session = ChunkedFileImportSession(source: folder, directory: staged)

        do {
            _ = try await session.run()
            XCTFail("A directory must not be copied as a stream.")
        } catch let error as SecurityScopedFileCopier.CopyError {
            XCTAssertEqual(error, .notRegularFile)
        }
        XCTAssertEqual(try stagedEntries(in: staged), [])
    }

    func testASessionOnlyRunsOnce() async throws {
        let root = try temporaryDirectory()
        let source = try write(Data("package".utf8), named: "Once.ipa", in: root)
        let session = ChunkedFileImportSession(
            source: source,
            directory: root.appendingPathComponent("staged", isDirectory: true)
        )
        _ = try await session.run()

        do {
            _ = try await session.run()
            XCTFail("A finished session must not start again.")
        } catch let error as SecurityScopedFileCopier.CopyError {
            XCTAssertEqual(error, .stagingFailed("This import has already been started."))
        }
    }

    func testProgressFractionIsClampedAndZeroWhenTheSizeIsUnknown() {
        XCTAssertEqual(FileImportProgress(bytesCopied: 50, totalBytes: 200).fraction, 0.25, accuracy: 0.0001)
        XCTAssertEqual(FileImportProgress(bytesCopied: 500, totalBytes: 200).fraction, 1)
        XCTAssertEqual(FileImportProgress(bytesCopied: 5, totalBytes: 0).fraction, 0)
    }

    // MARK: - Helpers

    private func makeSession(source: URL, staged: URL, recorder: ImportRecorder) -> ChunkedFileImportSession {
        ChunkedFileImportSession(
            source: source,
            directory: staged,
            chunkSize: chunkSize,
            onProgress: { recorder.record(progress: $0) },
            onStateChange: { recorder.record(state: $0) }
        )
    }

    private func waitUntil(
        _ description: String,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ condition: @Sendable () async -> Bool
    ) async throws {
        for _ in 0..<1_000 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out waiting for \(description).", file: file, line: line)
    }

    private func write(_ data: Data, named name: String, in directory: URL) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    private func stagedEntries(in directory: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChunkedImportTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    /// Deterministic noise, so a swapped or repeated chunk would change the file contents.
    private static func payload(byteCount: Int, seed: UInt8 = 1) -> Data {
        var state = UInt32(seed) &* 2_654_435_761 &+ 1
        var bytes = [UInt8](repeating: 0, count: byteCount)
        for index in bytes.indices {
            state = state &* 1_664_525 &+ 1_013_904_223
            bytes[index] = UInt8(truncatingIfNeeded: state >> 16)
        }
        return Data(bytes)
    }
}

/// Collects callbacks from the copy worker and can request pauses from inside a progress callback,
/// which makes each pause point exact instead of timing dependent.
private final class ImportRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var copied: [Int64] = []
    private var observedStates: [FileImportState] = []
    private var pauseThresholds: [Int64]
    private var session: ChunkedFileImportSession?

    init(pauseAfter threshold: Int64? = nil) {
        pauseThresholds = threshold.map { [$0] } ?? []
    }

    init(pausesAfter thresholds: [Int64]) {
        pauseThresholds = thresholds
    }

    func attach(_ session: ChunkedFileImportSession) {
        withLock { self.session = session }
    }

    func record(progress: FileImportProgress) {
        let target: ChunkedFileImportSession? = withLock {
            copied.append(progress.bytesCopied)
            guard let threshold = pauseThresholds.first, progress.bytesCopied >= threshold else { return nil }
            pauseThresholds.removeFirst()
            return session
        }
        target?.pause()
    }

    func record(state: FileImportState) {
        withLock { observedStates.append(state) }
    }

    var copiedBytes: [Int64] { withLock { copied } }
    var states: [FileImportState] { withLock { observedStates } }

    /// Counts pauses instead of comparing state lists, so a wait cannot match an earlier pause.
    var pauseCount: Int { withLock { observedStates.filter { $0 == .paused }.count } }

    private func withLock<Value>(_ body: () -> Value) -> Value {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}
