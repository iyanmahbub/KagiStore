//
//  DownloadManagerTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

final class DownloadManagerTests: XCTestCase {
    func testIdenticalAdmissionReturnsOneQueueEntryEvenWithDifferentReservedDestinations() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let client = DownloadHTTPStub(body: Data("verified package".utf8))
        let manager = DownloadManager(http: client, allowedRoot: fixture.root)
        let first = DownloadRequest(
            url: fixture.url, destination: fixture.root.appendingPathComponent("first.ipa"),
            expectedSize: 16, suggestedName: "first.ipa")
        let duplicate = DownloadRequest(
            url: fixture.url, destination: fixture.root.appendingPathComponent("second.ipa"),
            expectedSize: 16, suggestedName: "second.ipa")

        let firstID = await manager.enqueue(first)
        let secondID = await manager.enqueue(duplicate)
        XCTAssertEqual(firstID, secondID)
        let snapshot = await manager.snapshot()
        XCTAssertEqual(snapshot.count, 1)
        XCTAssertEqual(snapshot.first?.0.destination, first.destination)
    }

    func testRotatedSignedURLForSamePublicationIsAdmittedOnlyOnce() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let manager = DownloadManager(
            http: DownloadHTTPStub(body: Data("package".utf8)), allowedRoot: fixture.root)
        let provenance = LibraryEntry.SourceProvenance(
            feedID: URL(string: "https://feed.example/apps.json")!,
            appRecordID: "com.example.app", version: "2.0",
            linkID: "sha256:" + String(repeating: "b", count: 64))
        let first = await manager.enqueue(DownloadRequest(
            url: URL(string: "https://cdn.example/app.ipa?token=old")!,
            destination: fixture.root.appendingPathComponent("one.ipa"),
            expectedChecksum: String(repeating: "b", count: 64),
            sourceProvenance: provenance,
            expectedBundleIdentifier: "com.example.app", expectedVersion: "2.0"))
        let rotated = await manager.enqueue(DownloadRequest(
            url: URL(string: "https://cdn.example/app.ipa?token=new")!,
            destination: fixture.root.appendingPathComponent("two.ipa"),
            expectedChecksum: String(repeating: "b", count: 64),
            sourceProvenance: provenance,
            expectedBundleIdentifier: "com.example.app", expectedVersion: "2.0"))
        XCTAssertEqual(first, rotated)
        let snapshot = await manager.snapshot()
        XCTAssertEqual(snapshot.count, 1)
    }

    func testAdmissionDoesNotCollapseDistinctExpectedUpdateIdentities() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let client = DownloadHTTPStub(body: Data("same source".utf8))
        let manager = DownloadManager(http: client, allowedRoot: fixture.root)
        let first = await manager.enqueue(DownloadRequest(
            url: fixture.url,
            destination: fixture.root.appendingPathComponent("first.ipa"),
            expectedBundleIdentifier: "com.example.first", expectedVersion: "2.0"))
        let differentIdentity = await manager.enqueue(DownloadRequest(
            url: fixture.url,
            destination: fixture.root.appendingPathComponent("second.ipa"),
            expectedBundleIdentifier: "com.example.second", expectedVersion: "2.0"))
        XCTAssertNotEqual(first, differentIdentity)
        let snapshot = await manager.snapshot()
        XCTAssertEqual(snapshot.count, 2)
    }

    func testIntegrityIsCheckedBeforeDestinationPublication() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let client = DownloadHTTPStub(body: Data("tampered bytes".utf8))
        let manager = DownloadManager(http: client, allowedRoot: fixture.root)
        let destination = fixture.root.appendingPathComponent("app.ipa")
        let request = DownloadRequest(
            url: fixture.url, destination: destination,
            expectedChecksum: String(repeating: "0", count: 64),
            expectedSize: 14, suggestedName: "app.ipa")

        let id = await manager.enqueue(request)
        let state = await waitForTerminal(manager, id: id)
        guard case .failed(let message) = state else {
            return XCTFail("Expected failed integrity validation, got \(String(describing: state))")
        }
        XCTAssertTrue(message.contains("integrity validation"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }

    func testPauseAndResumeWithoutValidatorRestartsFromByteZero() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let payload = Data("resumed package".utf8)
        let client = DownloadHTTPStub(
            body: payload, hasResumeValidator: false, pauseFirstTransfer: true)
        let manager = DownloadManager(http: client, allowedRoot: fixture.root)
        let destination = fixture.root.appendingPathComponent("paused.ipa")
        let id = await manager.enqueue(DownloadRequest(
            url: fixture.url, destination: destination,
            expectedSize: Int64(payload.count), suggestedName: "paused.ipa"))

        var observedPartial = false
        for _ in 0..<200 {
            if case .running(let received, _)? = await manager.state(of: id), received >= 3 {
                observedPartial = true
                break
            }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(observedPartial, "first response should write a partial before pausing")
        await manager.pause(id)
        var observedPause = false
        for _ in 0..<200 {
            if case .paused? = await manager.state(of: id) {
                observedPause = true
                break
            }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(observedPause)
        await manager.resume(id)

        let state = await waitForTerminal(manager, id: id)
        guard case .finished(let completedURL) = state else {
            return XCTFail("Expected successful restart after resume, got \(String(describing: state))")
        }
        XCTAssertEqual(try Data(contentsOf: completedURL), payload)
        let requests = await client.requests
        XCTAssertEqual(requests.count, 2)
        XCTAssertNil(requests[1].value(forHTTPHeaderField: "Range"))
    }

    func testChangedRangeValidatorDiscardsOldRepresentation() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let payload = Data("current package".utf8)
        let client = DownloadHTTPStub(body: payload, changedRangeValidator: true)
        let manager = DownloadManager(http: client, allowedRoot: fixture.root)
        let destination = fixture.root.appendingPathComponent("changed.ipa")
        let id = UUID()
        let request = DownloadRequest(
            id: id, url: fixture.url, destination: destination,
            expectedSize: Int64(payload.count), suggestedName: "changed.ipa")
        let prefix = Data("old".utf8)
        try prefix.write(to: fixture.root.appendingPathComponent(".\(id.uuidString).part"))
        var hash = SHA256()
        hash.process(prefix)
        let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
        let persistence = PersistentDownloadQueue(
            fileURL: fixture.root.appendingPathComponent("queue.json"))
        try persistence.save([.init(
            request: request, receivedBytes: Int64(prefix.count),
            expectedBytes: Int64(payload.count), partialDigest: digest,
            validatorKind: "etag", validatorValue: "\"v1\"", state: "paused")])

        await manager.restorePersistentQueue(from: persistence)
        let state = await waitForTerminal(manager, id: id)
        guard case .finished(let completedURL) = state else {
            return XCTFail("Expected a clean transfer after validator change, got \(String(describing: state))")
        }
        XCTAssertEqual(try Data(contentsOf: completedURL), payload)
        let requests = await client.requests
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests[0].value(forHTTPHeaderField: "Range"), "bytes=3-")
        XCTAssertNil(requests[1].value(forHTTPHeaderField: "Range"))
    }

    func testRejectedResumeRangeDiscardsPrefixAndRetriesFromZero() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let payload = Data("fresh package".utf8)
        let client = DownloadHTTPStub(body: payload, rangeRejection: 416)
        let manager = DownloadManager(http: client, allowedRoot: fixture.root)
        let destination = fixture.root.appendingPathComponent("resumed.ipa")
        let id = UUID()
        let request = DownloadRequest(
            id: id, url: fixture.url, destination: destination,
            expectedSize: Int64(payload.count), suggestedName: "resumed.ipa")
        let partial = fixture.root.appendingPathComponent(".\(id.uuidString).part")
        let prefix = Data("old".utf8)
        try prefix.write(to: partial)
        var hash = SHA256()
        hash.process(prefix)
        let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
        let queueFile = fixture.root.appendingPathComponent("queue.json")
        let persistence = PersistentDownloadQueue(fileURL: queueFile)
        try persistence.save([
            .init(
                request: request, receivedBytes: Int64(prefix.count),
                expectedBytes: Int64(payload.count), partialDigest: digest,
                validatorKind: "etag", validatorValue: "\"v1\"", state: "paused")
        ])

        await manager.restorePersistentQueue(from: persistence)
        let state = await waitForTerminal(manager, id: id)
        guard case .finished(let completedURL) = state else {
            return XCTFail("Expected successful clean restart, got \(String(describing: state))")
        }
        XCTAssertEqual(try Data(contentsOf: completedURL), payload)
        let requests = await client.requests
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests[0].value(forHTTPHeaderField: "Range"), "bytes=3-")
        XCTAssertNil(requests[1].value(forHTTPHeaderField: "Range"))
    }

    func testUpdateIdentityAndSourceMetadataSurvivePersistentQueueRestore() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let feed = URL(string: "https://source.example/feed.json")!
        let request = DownloadRequest(
            url: fixture.url,
            destination: fixture.root.appendingPathComponent("update.ipa"),
            sourceProvenance: LibraryEntry.SourceProvenance(
                feedID: feed, appRecordID: "com.example.app", version: "2.0-beta.1",
                linkID: "sha256:" + String(repeating: "a", count: 64)),
            releaseChannel: "beta",
            expectedBundleIdentifier: "com.example.app",
            expectedVersion: "2.0-beta.1")
        let persistence = PersistentDownloadQueue(
            fileURL: fixture.root.appendingPathComponent("queue.json"))
        try persistence.save([.init(request: request, state: "queued")])
        let restored = try XCTUnwrap(persistence.load().first?.request)
        XCTAssertEqual(restored.expectedBundleIdentifier, "com.example.app")
        XCTAssertEqual(restored.expectedVersion, "2.0-beta.1")
        XCTAssertEqual(restored.releaseChannel, "beta")
        XCTAssertEqual(restored.sourceProvenance?.feedID, feed)
    }

    func testPersistentQueueRejectsMismatchedUpdateProvenance() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let request = DownloadRequest(
            url: fixture.url,
            destination: fixture.root.appendingPathComponent("update.ipa"),
            sourceProvenance: LibraryEntry.SourceProvenance(
                feedID: URL(string: "https://source.example/feed.json")!,
                appRecordID: "com.example.app", version: "2.0",
                linkID: "metadata:publication"),
            expectedBundleIdentifier: "com.example.app",
            expectedVersion: "2.1")
        let persistence = PersistentDownloadQueue(
            fileURL: fixture.root.appendingPathComponent("queue.json"))
        try persistence.save([.init(request: request, state: "queued")])
        XCTAssertTrue(persistence.load().isEmpty)
    }

    func testPersistentQueueOmitsSignedRetrievalURLs() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let secretURL = URL(string: "https://example.test/app.ipa?signature=never-persist")!
        let request = DownloadRequest(
            url: secretURL, destination: fixture.root.appendingPathComponent("signed.ipa"))
        let file = fixture.root.appendingPathComponent("queue.json")
        let persistence = PersistentDownloadQueue(fileURL: file)
        try persistence.save([.init(request: request, state: "queued")])

        let serialized = String(decoding: try Data(contentsOf: file), as: UTF8.self)
        XCTAssertFalse(serialized.contains("never-persist"))
        XCTAssertTrue(persistence.load().isEmpty)
    }

    func testExpiredSignedURLFailureDoesNotExposeQuerySecret() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let url = URL(string: "https://example.test/app.ipa?token=do-not-log-this")!
        let client = DownloadHTTPStub(
            body: Data(), failure: StoreError.httpStatus(code: 410, url: url.absoluteString))
        let manager = DownloadManager(http: client, allowedRoot: fixture.root)
        let id = await manager.enqueue(
            DownloadRequest(url: url, destination: fixture.root.appendingPathComponent("expired.ipa")))

        let state = await waitForTerminal(manager, id: id)
        guard case .failed(let message) = state else {
            return XCTFail("Expected expired-link failure, got \(String(describing: state))")
        }
        XCTAssertTrue(message.contains("expired"))
        XCTAssertFalse(message.contains("do-not-log-this"))
        XCTAssertFalse(message.contains(url.absoluteString))
    }

    private func waitForTerminal(
        _ manager: DownloadManager, id: UUID,
        file: StaticString = #filePath, line: UInt = #line
    ) async -> DownloadState? {
        for _ in 0..<300 {
            if let state = await manager.state(of: id) {
                switch state {
                case .finished, .failed, .cancelled: return state
                case .queued, .running, .paused, .verifying: break
                }
            }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("Download did not reach a terminal state", file: file, line: line)
        return await manager.state(of: id)
    }
}

private struct Fixture {
    let root: URL
    let url: URL

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("download-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        url = URL(string: "https://example.test/package.ipa")!
    }

    func cleanup() { try? FileManager.default.removeItem(at: root) }
}

private actor DownloadHTTPStub: HTTPClient {
    private let body: Data
    private let rangeRejection: Int?
    private let changedRangeValidator: Bool
    private let hasResumeValidator: Bool
    private let pauseFirstTransfer: Bool
    private let failure: (any Error)?
    private(set) var requests: [URLRequest] = []

    init(
        body: Data, rangeRejection: Int? = nil,
        changedRangeValidator: Bool = false,
        hasResumeValidator: Bool = true,
        pauseFirstTransfer: Bool = false,
        failure: (any Error)? = nil
    ) {
        self.body = body
        self.rangeRejection = rangeRejection
        self.changedRangeValidator = changedRangeValidator
        self.hasResumeValidator = hasResumeValidator
        self.pauseFirstTransfer = pauseFirstTransfer
        self.failure = failure
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        (Data(), response(for: request, status: 200, headers: [:]))
    }

    func data(for request: URLRequest, maximumSize: Int64) async throws -> (Data, HTTPURLResponse) {
        (Data(), response(for: request, status: 200, headers: [:]))
    }

    func metadata(for request: URLRequest) async throws -> HTTPURLResponse {
        var headers = ["Content-Length": "\(body.count)"]
        if hasResumeValidator { headers["ETag"] = "\"v1\"" }
        return response(for: request, status: 200, headers: headers)
    }

    func bytes(
        for request: URLRequest, limit: Int64?,
        onChunk: @escaping @Sendable (Data, Int64, Int64?) -> Void
    ) async throws -> HTTPURLResponse {
        requests.append(request)
        if let failure { throw failure }
        if pauseFirstTransfer, requests.count == 1 {
            let prefix = Data(body.prefix(3))
            onChunk(prefix, Int64(prefix.count), Int64(body.count))
            try await Task.sleep(nanoseconds: 60_000_000_000)
        }
        if let range = request.value(forHTTPHeaderField: "Range") {
            if let rangeRejection {
                throw StoreError.httpStatus(code: rangeRejection, url: request.url?.absoluteString ?? "")
            }
            if changedRangeValidator,
                let marker = range.range(of: "bytes="),
                let offset = Int64(range[marker.upperBound...].dropLast())
            {
                let suffix = Data(body.dropFirst(Int(offset)))
                onChunk(suffix, Int64(suffix.count), Int64(suffix.count))
                let end = offset + Int64(suffix.count) - 1
                return response(for: request, status: 206, headers: [
                    "Content-Length": "\(suffix.count)",
                    "Content-Range": "bytes \(offset)-\(end)/\(body.count)",
                    "ETag": "\"v2\"",
                ])
            }
        }
        guard Int64(body.count) <= (limit ?? Int64.max) else {
            throw StoreError.downloadTooLarge(limit: limit ?? 0)
        }
        onChunk(body, Int64(body.count), Int64(body.count))
        return response(
            for: request, status: 200,
            headers: ["Content-Length": "\(body.count)", "ETag": "\"v1\""])
    }

    private func response(
        for request: URLRequest, status: Int,
        headers: [String: String]
    ) -> HTTPURLResponse {
        HTTPURLResponse(
            url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
            headerFields: headers)!
    }
}
