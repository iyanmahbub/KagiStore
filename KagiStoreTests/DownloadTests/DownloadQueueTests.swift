//
//  DownloadQueueTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// Download state progress math.
final class DownloadQueueTests: XCTestCase {
    func testFractionNeedsBothNumbers() {
        XCTAssertEqual(
            DownloadState.running(received: 5, total: 10).fraction,
            0.5)
        XCTAssertNil(DownloadState.running(received: 5, total: nil).fraction)
        XCTAssertNil(DownloadState.queued.fraction)
    }

    func testStatesAreEquatable() {
        XCTAssertEqual(DownloadState.queued, .queued)
        XCTAssertNotEqual(DownloadState.cancelled, .queued)
    }

    func testPersistentQueueRoundTripsSafeTransferMetadataAndIsIdempotent() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = PersistentDownloadQueue(fileURL: root.appendingPathComponent("queue.json"))
        let id = UUID()
        let destination = root.appendingPathComponent("Downloads/app.ipa")
        let request = DownloadRequest(
            id: id, url: URL(string: "https://example.test/app.ipa")!,
            destination: destination, expectedSize: 1200,
            suggestedName: "app.ipa", displayTitle: "Example",
            releaseChannel: "stable")
        let record = PersistentDownloadQueue.Record(
            request: request, receivedBytes: 512, expectedBytes: 1200,
            validatorKind: "etag", validatorValue: "\"revision-1\"", state: "paused", retries: 2)
        try store.save([record, record])

        let first = store.load()
        let second = store.load()
        XCTAssertEqual(first.count, 1)
        XCTAssertEqual(second.count, 1)
        XCTAssertEqual(first[0].request.id, id)
        XCTAssertEqual(first[0].receivedBytes, 512)
        XCTAssertEqual(first[0].validatorValue, "\"revision-1\"")
        XCTAssertEqual(first[0].retries, 2)
        XCTAssertEqual(first[0].request.releaseChannel, "stable")
    }

    func testLegacyDownloadRequestDecodesWithoutNewMetadata() throws {
        let id = UUID()
        let encoded = "{\"id\":\"\(id.uuidString)\",\"url\":\"https://example.test/old.ipa\",\"destination\":\"file:///tmp/old.ipa\"}"
        let request = try JSONDecoder().decode(DownloadRequest.self, from: Data(encoded.utf8))
        XCTAssertEqual(request.id, id)
        XCTAssertEqual(request.suggestedName, "old.ipa")
        XCTAssertNil(request.displayTitle)
        XCTAssertNil(request.releaseChannel)
    }

    func testPersistentQueueOmitsURLsWithRetrievalSecrets() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = PersistentDownloadQueue(fileURL: root.appendingPathComponent("queue.json"))
        let request = DownloadRequest(
            url: URL(string: "https://example.test/app.ipa?signature=private")!,
            destination: root.appendingPathComponent("app.ipa"))
        try store.save([PersistentDownloadQueue.Record(request: request)])
        XCTAssertTrue(store.load().isEmpty)
        let saved = try String(contentsOf: root.appendingPathComponent("queue.json"), encoding: .utf8)
        XCTAssertFalse(saved.contains("signature"))
        XCTAssertFalse(saved.contains("private"))
    }

    func testCompletedPackageAndHistoryMetadataAreNotReplayedOrDeleted() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let package = root.appendingPathComponent("already-finished.ipa")
        let bytes = Data("completed-package".utf8)
        try bytes.write(to: package)
        let request = DownloadRequest(
            url: URL(string: "https://example.test/already-finished.ipa")!,
            destination: package, displayTitle: "Completed package")
        let store = PersistentDownloadQueue(fileURL: root.appendingPathComponent("queue.json"))
        try store.save([.init(
            request: request, receivedBytes: Int64(bytes.count), expectedBytes: Int64(bytes.count),
            state: "completed", failureClassification: "completed")])
        let manager = DownloadManager(allowedRoot: root)
        await manager.restorePersistentQueue(from: store)
        let snapshot = await manager.snapshot()
        XCTAssertTrue(snapshot.isEmpty)
        XCTAssertEqual(try Data(contentsOf: package), bytes)
        XCTAssertEqual(store.load().first?.failureClassification, "completed")
    }

    func testMalformedAndUnsupportedQueueMetadataIsIgnoredWithoutDeletion() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("queue.json")
        let store = PersistentDownloadQueue(fileURL: file)
        try Data("{not-json".utf8).write(to: file)
        XCTAssertTrue(store.load().isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        try Data(#"{"version":999,"records":[]}"#.utf8).write(to: file)
        XCTAssertTrue(store.load().isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
    }
}
