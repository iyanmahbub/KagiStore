//
//  BoundedTransferTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// Bounded transfers: the byte budget is enforced by the client on
/// both the advertised length and the streamed total, and a refused
/// or unverifiable download never produces a finished file.
final class BoundedTransferTests: XCTestCase {
    // MARK: - Client enforcement (stubbed transport)

    private final class StubURLProtocol: URLProtocol {
        struct Script: Sendable {
            let headers: [String: String]
            let chunks: [Data]
        }

        private final class ScriptStorage: @unchecked Sendable {
            private let lock = NSLock()
            private var value: Script?

            func read() -> Script? {
                lock.lock()
                defer { lock.unlock() }
                return value
            }

            func write(_ value: Script?) {
                lock.lock()
                defer { lock.unlock() }
                self.value = value
            }
        }

        private static let scriptStorage = ScriptStorage()

        static var script: Script? {
            get { scriptStorage.read() }
            set { scriptStorage.write(newValue) }
        }

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            guard let script = Self.script, let url = request.url,
                let response = HTTPURLResponse(
                    url: url, statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: script.headers)
            else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            client?.urlProtocol(
                self, didReceive: response,
                cacheStoragePolicy: .notAllowed)
            for chunk in script.chunks {
                client?.urlProtocol(self, didLoad: chunk)
            }
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}
    }

    private func stubbedClient() -> URLSessionHTTPClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        return URLSessionHTTPClient(configuration: configuration)
    }

    override func tearDown() {
        StubURLProtocol.script = nil
    }

    func testAdvertisedOversizeIsRefusedBeforeTheBody() async throws {
        StubURLProtocol.script = .init(
            headers: ["Content-Length": "100"],
            chunks: [Data(repeating: 1, count: 1)])
        do {
            _ = try await stubbedClient().bytes(
                for: URLRequest(url: URL(string: "https://x.test/a")!),
                limit: 10
            ) { _, _, _ in }
            XCTFail("expected downloadTooLarge")
        } catch let error as StoreError {
            guard case .downloadTooLarge(let limit) = error else {
                return XCTFail("expected downloadTooLarge, got \(error)")
            }
            XCTAssertEqual(limit, 10)
        }
    }

    func testStreamOverBudgetIsRefusedMidFlight() async throws {
        StubURLProtocol.script = .init(
            headers: ["Content-Type": "application/octet-stream"],
            chunks: [
                Data(repeating: 1, count: 6),
                Data(repeating: 2, count: 6),
            ])
        do {
            _ = try await stubbedClient().bytes(
                for: URLRequest(url: URL(string: "https://x.test/b")!),
                limit: 10
            ) { _, _, _ in }
            XCTFail("expected downloadTooLarge")
        } catch let error as StoreError {
            guard case .downloadTooLarge = error else {
                return XCTFail("expected downloadTooLarge, got \(error)")
            }
        }
    }

    func testExactBytesWithinTheBudgetArePreserved() async throws {
        let payload = Data("verified download".utf8)
        StubURLProtocol.script = .init(
            headers: ["Content-Length": "\(payload.count)"],
            chunks: [payload])
        let received = ChunkRecorder()
        let response = try await stubbedClient().bytes(
            for: URLRequest(url: URL(string: "https://x.test/c")!),
            limit: 1_024
        ) { chunk, _, _ in received.append(chunk) }
        XCTAssertEqual(response.statusCode, 200)
        XCTAssertEqual(received.data, payload)
    }

    // MARK: - Queue behaviour (scripted client)

    /// Collects streamed chunks from a callback the client is free to run on
    /// another thread; a captured `var` cannot be mutated there under Swift 6.
    private final class ChunkRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var storage = Data()

        func append(_ chunk: Data) {
            lock.lock()
            defer { lock.unlock() }
            storage.append(chunk)
        }

        var data: Data {
            lock.lock()
            defer { lock.unlock() }
            return storage
        }
    }

    private final class FakeHTTPClient: HTTPClient, @unchecked Sendable {
        enum Script: Sendable {
            /// Stream these chunks; a compliant client refuses once the
            /// running total passes the limit it was handed.
            case stream(
                chunks: [Data], total: Int64?, status: Int = 200,
                headers: [String: String] = [:])
            /// Fail the transfer with this error.
            case refuse(StoreError)
        }

        private var scripts: [Script]
        private let delayNanoseconds: UInt64
        private let metadataHeaders: [String: String]
        private let onChunkDone: (@Sendable () -> Void)?
        private let lock = NSLock()
        private var storedRequests: [URLRequest] = []
        private(set) var receivedLimit: Int64?

        var requests: [URLRequest] {
            lock.lock(); defer { lock.unlock() }
            return storedRequests
        }

        private func record(_ request: URLRequest) {
            lock.lock(); storedRequests.append(request); lock.unlock()
        }

        private func nextScript() -> Script? {
            lock.lock()
            defer { lock.unlock() }
            guard !scripts.isEmpty else { return nil }
            return scripts.removeFirst()
        }

        init(
            script: Script, scripts: [Script]? = nil,
            delayNanoseconds: UInt64 = 0,
            metadataHeaders: [String: String] = ["ETag": "\"fixture-v1\""],
            onChunkDone: (@Sendable () -> Void)? = nil
        ) {
            self.scripts = scripts ?? [script]
            self.delayNanoseconds = delayNanoseconds
            self.metadataHeaders = metadataHeaders
            self.onChunkDone = onChunkDone
        }

        func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            throw StoreError.networkUnavailable("not used")
        }

        func metadata(for request: URLRequest) async throws -> HTTPURLResponse {
            HTTPURLResponse(
                url: request.url ?? URL(string: "https://x.test/")!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: metadataHeaders
            )!
        }

        func bytes(
            for request: URLRequest, limit: Int64?,
            onChunk: @escaping @Sendable (Data, Int64, Int64?) -> Void
        ) async throws -> HTTPURLResponse {
            record(request)
            receivedLimit = limit
            let url = request.url ?? URL(string: "https://x.test/")!
            guard let script = nextScript() else {
                throw StoreError.networkUnavailable("no scripted response remains")
            }
            switch script {
            case .refuse(let error):
                throw error
            case .stream(let chunks, let total, let status, let headers):
                var received: Int64 = 0
                for (index, chunk) in chunks.enumerated() {
                    // Never write into a transfer the queue already
                    // cancelled — including one cancelled before this
                    // call started.
                    try Task.checkCancellation()
                    // The first chunk lands immediately so a partial
                    // file exists; later chunks are slow enough that
                    // a cancel can land mid-stream.
                    if index > 0, delayNanoseconds > 0 {
                        try await Task.sleep(nanoseconds: delayNanoseconds)
                    }
                    received += Int64(chunk.count)
                    if let limit, received > limit {
                        throw StoreError.downloadTooLarge(limit: limit)
                    }
                    onChunk(chunk, received, total)
                }
                onChunkDone?()
                return HTTPURLResponse(
                    url: url, statusCode: status,
                    httpVersion: "HTTP/1.1",
                    headerFields: headers)!
            }
        }
    }

    private struct Transfer {
        let id: UUID
        let destination: URL
    }

    private func enqueue(
        _ manager: DownloadManager,
        checksum: String? = nil,
        size: Int64? = nil,
        name: String = "pkg.ipa"
    ) async -> Transfer {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("dl-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent(name)
        let request = DownloadRequest(
            url: URL(string: "https://downloads.test/\(name)")!,
            destination: destination,
            expectedChecksum: checksum,
            expectedSize: size)
        let id = await manager.enqueue(request)
        return Transfer(id: id, destination: destination)
    }

    private func wait(
        for manager: DownloadManager, id: UUID,
        timeout: TimeInterval = 5,
        until predicate: @escaping (DownloadState) -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let state = await manager.state(of: id), predicate(state) {
                return
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("state never matched within \(timeout)s")
    }

    private func partialFile(of transfer: Transfer) -> URL {
        transfer.destination.deletingLastPathComponent()
            .appendingPathComponent(".\(transfer.id.uuidString).part")
    }

    func testPersistentRestartResumesOnlyExactValidatedPartialThroughHTTPClient() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let id = UUID()
        let partial = directory.appendingPathComponent(".\(id.uuidString).part")
        try Data("abc".utf8).write(to: partial)
        let request = DownloadRequest(
            id: id, url: URL(string: "https://downloads.test/package.ipa")!,
            destination: directory.appendingPathComponent("package.ipa"), expectedSize: 6,
            suggestedName: "package.ipa", displayTitle: "Package", releaseChannel: "stable")
        let persistence = PersistentDownloadQueue(fileURL: directory.appendingPathComponent("queue-v1.json"))
        try persistence.save([
            .init(
                request: request, receivedBytes: 3, expectedBytes: 6,
                partialDigest: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
                validatorKind: "etag", validatorValue: "\"fixture-v1\"", state: "paused")
        ])
        let http = FakeHTTPClient(
            script: .stream(
                chunks: [Data("def".utf8)], total: 3, status: 206,
                headers: ["Content-Range": "bytes 3-5/6", "ETag": "\"fixture-v1\"", "Content-Length": "3"]))
        let manager = DownloadManager(http: http, allowedRoot: root)
        await manager.restorePersistentQueue(from: persistence)
        try await wait(for: manager, id: id) {
            if case .finished = $0 { return true }; return false
        }

        XCTAssertEqual(try Data(contentsOf: request.destination), Data("abcdef".utf8))
        XCTAssertEqual(http.requests.first?.value(forHTTPHeaderField: "Range"), "bytes=3-")
        XCTAssertEqual(http.requests.first?.value(forHTTPHeaderField: "If-Range"), "\"fixture-v1\"")
    }

    func testMissingPersistedPartialRestartsAtZero() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let id = UUID()
        let request = DownloadRequest(
            id: id, url: URL(string: "https://downloads.test/package.ipa")!,
            destination: directory.appendingPathComponent("package.ipa"), expectedSize: 3)
        let persistence = PersistentDownloadQueue(fileURL: directory.appendingPathComponent("queue-v1.json"))
        try persistence.save([
            .init(
                request: request, receivedBytes: 3, expectedBytes: 3,
                partialDigest: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
                validatorKind: "etag", validatorValue: "\"fixture-v1\"", state: "paused")
        ])
        let http = FakeHTTPClient(
            script: .stream(
                chunks: [Data("new".utf8)], total: 3,
                headers: ["Content-Length": "3"]))
        let manager = DownloadManager(http: http, allowedRoot: root)
        await manager.restorePersistentQueue(from: persistence)
        try await wait(for: manager, id: id) {
            if case .finished = $0 { return true }; return false
        }

        XCTAssertNil(http.requests.first?.value(forHTTPHeaderField: "Range"))
        XCTAssertEqual(try Data(contentsOf: request.destination), Data("new".utf8))
    }

    func testChangedPersistedPartialRestartsAtZero() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let id = UUID()
        let partial = directory.appendingPathComponent(".\(id.uuidString).part")
        try Data("xyz".utf8).write(to: partial)
        let request = DownloadRequest(
            id: id, url: URL(string: "https://downloads.test/package.ipa")!,
            destination: directory.appendingPathComponent("package.ipa"), expectedSize: 3)
        let persistence = PersistentDownloadQueue(fileURL: directory.appendingPathComponent("queue-v1.json"))
        try persistence.save([
            .init(
                request: request, receivedBytes: 3, expectedBytes: 3,
                partialDigest: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
                validatorKind: "etag", validatorValue: "\"fixture-v1\"", state: "paused")
        ])
        let http = FakeHTTPClient(
            script: .stream(
                chunks: [Data("new".utf8)], total: 3,
                headers: ["Content-Length": "3"]))
        let manager = DownloadManager(http: http, allowedRoot: root)
        await manager.restorePersistentQueue(from: persistence)
        try await wait(for: manager, id: id) {
            if case .finished = $0 { return true }; return false
        }

        XCTAssertNil(http.requests.first?.value(forHTTPHeaderField: "Range"))
        XCTAssertEqual(try Data(contentsOf: request.destination), Data("new".utf8))
    }

    func testDuplicateRequestIdentifiersDoNotReplaceQueuedWork() async throws {
        let payload = Data("first request".utf8)
        let fake = FakeHTTPClient(
            script: .stream(
                chunks: [payload], total: Int64(payload.count)))
        let manager = DownloadManager(http: fake)
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "dedupe-\(UUID().uuidString)",
                isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let id = UUID()
        let firstDestination = directory.appendingPathComponent("first.ipa")
        let secondDestination = directory.appendingPathComponent("second.ipa")
        let url = URL(string: "https://downloads.test/file.ipa")!
        _ = await manager.enqueue(
            DownloadRequest(
                id: id, url: url,
                destination: firstDestination))
        _ = await manager.enqueue(
            DownloadRequest(
                id: id, url: url,
                destination: secondDestination))
        try await wait(for: manager, id: id) {
            if case .finished = $0 { return true }
            return false
        }
        XCTAssertEqual(try Data(contentsOf: firstDestination), payload)
        XCTAssertFalse(FileManager.default.fileExists(atPath: secondDestination.path))
        XCTAssertEqual(fake.requests.count, 1)
    }

    func testStalePartialCleanupIsScopedToOldUUIDFiles() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "partial-cleanup-\(UUID().uuidString)",
                isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let oldID = UUID()
        let stale = directory.appendingPathComponent(".\(oldID.uuidString).part")
        try Data("stale".utf8).write(to: stale)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-2 * 86_400)],
            ofItemAtPath: stale.path)
        let unrelated = directory.appendingPathComponent(".keep.part")
        try Data("keep".utf8).write(to: unrelated)
        let manager = DownloadManager(
            http: FakeHTTPClient(
                script: .refuse(.networkUnavailable("unused"))))

        let removed = try await manager.cleanStalePartials(
            in: directory, olderThan: 86_400)
        XCTAssertEqual(removed, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stale.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: unrelated.path))
    }

    func testExistingDestinationIsNotOverwritten() async throws {
        let original = Data("keep existing file".utf8)
        let fake = FakeHTTPClient(
            script: .stream(
                chunks: [Data("replacement".utf8)], total: 11))
        let manager = DownloadManager(http: fake)
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "no-overwrite-\(UUID().uuidString)",
                isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("existing.ipa")
        try original.write(to: destination)
        let request = DownloadRequest(
            url: URL(string: "https://downloads.test/existing.ipa")!,
            destination: destination)
        let id = await manager.enqueue(request)
        try await wait(for: manager, id: id) {
            if case .failed = $0 { return true }
            return false
        }
        XCTAssertEqual(try Data(contentsOf: destination), original)
        XCTAssertTrue(fake.requests.isEmpty, "refuse before making a network request")
    }

    func testSymlinkDestinationIsRejected() async throws {
        let fake = FakeHTTPClient(script: .stream(chunks: [Data([1])], total: 1))
        let manager = DownloadManager(http: fake)
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "symlink-dest-\(UUID().uuidString)",
                isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let target = directory.appendingPathComponent("target.ipa")
        let link = directory.appendingPathComponent("link.ipa")
        let original = Data("target".utf8)
        try original.write(to: target)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let id = await manager.enqueue(
            DownloadRequest(
                url: URL(string: "https://downloads.test/link.ipa")!,
                destination: link))
        try await wait(for: manager, id: id) {
            if case .failed = $0 { return true }
            return false
        }
        XCTAssertEqual(try Data(contentsOf: target), original)
        XCTAssertTrue(fake.requests.isEmpty)
    }

    func testByteLimitIsHandedToTheClient() async throws {
        let payload = Data(repeating: 7, count: 8)
        let fake = FakeHTTPClient(script: .stream(chunks: [payload], total: 8))
        let manager = DownloadManager(http: fake)
        await manager.setByteLimit(42)
        let transfer = await enqueue(manager, size: 8)
        try await wait(for: manager, id: transfer.id) {
            if case .finished = $0 { return true }
            if case .failed = $0 { return true }
            return false
        }
        XCTAssertEqual(
            fake.receivedLimit, 42,
            "the configured budget reaches the transport")
    }

    func testFinishedTransferKeepsExactlyTheStreamedBytes() async throws {
        let payload = Data("verified download".utf8)
        let manager = DownloadManager(
            http: FakeHTTPClient(
                script: .stream(
                    chunks: [payload], total: Int64(payload.count))))
        let transfer = await enqueue(manager, size: Int64(payload.count))
        try await wait(for: manager, id: transfer.id) {
            if case .finished = $0 { return true }
            return false
        }
        XCTAssertEqual(try Data(contentsOf: transfer.destination), payload)
        XCTAssertFalse(FileManager.default.fileExists(atPath: partialFile(of: transfer).path))
    }

    func testOrphanedPartialIsNeverResumedWithoutItsQueueValidator() async throws {
        let payload = Data("complete package bytes".utf8)
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "range-restart-\(UUID().uuidString)",
                isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let id = UUID()
        let destination = directory.appendingPathComponent("range.ipa")
        let partial = directory.appendingPathComponent(".\(id.uuidString).part")
        try Data("old partial".utf8).write(to: partial)

        let fake = FakeHTTPClient(
            script: .stream(
                chunks: [payload], total: Int64(payload.count)))
        let manager = DownloadManager(http: fake)
        let request = DownloadRequest(
            id: id,
            url: URL(string: "https://downloads.test/range.ipa")!,
            destination: destination,
            expectedSize: Int64(payload.count))
        _ = await manager.enqueue(request)
        try await wait(for: manager, id: id) {
            if case .finished = $0 { return true }
            if case .failed = $0 { return true }
            return false
        }

        guard let finalState = await manager.state(of: id),
            case .finished = finalState
        else {
            return XCTFail("transfer should finish after clean restart")
        }
        XCTAssertEqual(try Data(contentsOf: destination), payload)
        XCTAssertEqual(fake.requests.count, 1)
        XCTAssertNil(fake.requests[0].value(forHTTPHeaderField: "Range"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: partial.path))
    }

    func testPausedTransferResumesOnlyWithMatchingIfRangeValidator() async throws {
        let fullPayload = Data("12345678".utf8)
        let firstChunk = Data(fullPayload.prefix(4))
        let remainder = Data(fullPayload.suffix(4))
        let fullSize = Int64(fullPayload.count)
        let validator = "\"fixture-v1\""
        let firstResponse = FakeHTTPClient.Script.stream(
            chunks: [firstChunk, remainder], total: fullSize,
            headers: ["ETag": validator])
        let rangeResponse = FakeHTTPClient.Script.stream(
            chunks: [remainder], total: Int64(remainder.count), status: 206,
            headers: [
                "ETag": validator,
                "Content-Range": "bytes 4-7/8",
                "Content-Length": "4",
            ])
        let fake = FakeHTTPClient(
            script: firstResponse, scripts: [firstResponse, rangeResponse],
            delayNanoseconds: 500_000_000)
        let manager = DownloadManager(http: fake)
        let transfer = await enqueue(manager, size: fullSize)

        try await wait(for: manager, id: transfer.id) { state in
            guard case .running(let received, _) = state else { return false }
            return received == 4
        }
        await manager.pause(transfer.id)
        try await wait(for: manager, id: transfer.id) {
            if case .paused = $0 { return true }
            return false
        }
        await manager.resume(transfer.id)
        try await wait(for: manager, id: transfer.id) {
            if case .finished = $0 { return true }
            if case .failed = $0 { return true }
            return false
        }

        guard let finalState = await manager.state(of: transfer.id),
            case .finished = finalState
        else {
            return XCTFail("validated range transfer should finish")
        }
        XCTAssertEqual(try Data(contentsOf: transfer.destination), fullPayload)
        XCTAssertEqual(fake.requests.count, 2)
        XCTAssertEqual(
            fake.requests[0].value(forHTTPHeaderField: "If-Match"), validator)
        XCTAssertEqual(fake.requests[1].value(forHTTPHeaderField: "Range"), "bytes=4-")
        XCTAssertEqual(
            fake.requests[1].value(forHTTPHeaderField: "If-Range"), validator)
    }

    func testPausedTransferUsesLastModifiedWhenStrongETagIsUnavailable() async throws {
        let payload = Data("12345678".utf8)
        let firstChunk = Data(payload.prefix(4))
        let remainder = Data(payload.suffix(4))
        let modified = "Wed, 21 Oct 2015 07:28:00 GMT"
        let firstResponse = FakeHTTPClient.Script.stream(
            chunks: [firstChunk, remainder], total: Int64(payload.count),
            headers: ["Last-Modified": modified])
        let rangeResponse = FakeHTTPClient.Script.stream(
            chunks: [remainder], total: Int64(remainder.count), status: 206,
            headers: [
                "Last-Modified": modified,
                "Content-Range": "bytes 4-7/8",
                "Content-Length": "4",
            ])
        let fake = FakeHTTPClient(
            script: firstResponse, scripts: [firstResponse, rangeResponse],
            delayNanoseconds: 500_000_000,
            metadataHeaders: ["Last-Modified": modified])
        let manager = DownloadManager(http: fake)
        let transfer = await enqueue(manager, size: Int64(payload.count))

        try await wait(for: manager, id: transfer.id) { state in
            guard case .running(let received, _) = state else { return false }
            return received == 4
        }
        await manager.pause(transfer.id)
        try await wait(for: manager, id: transfer.id) {
            if case .paused = $0 { return true }
            return false
        }
        await manager.resume(transfer.id)
        try await wait(for: manager, id: transfer.id) {
            if case .finished = $0 { return true }
            if case .failed = $0 { return true }
            return false
        }

        guard let finalState = await manager.state(of: transfer.id),
            case .finished = finalState
        else {
            return XCTFail("Last-Modified validated range should finish")
        }
        XCTAssertEqual(try Data(contentsOf: transfer.destination), payload)
        XCTAssertEqual(
            fake.requests[0].value(forHTTPHeaderField: "If-Unmodified-Since"), modified)
        XCTAssertEqual(fake.requests[1].value(forHTTPHeaderField: "Range"), "bytes=4-")
        XCTAssertEqual(
            fake.requests[1].value(forHTTPHeaderField: "If-Range"), modified)
    }

    func testDownloadSinkCreatesMissingDestinationDirectory() async throws {
        let payload = Data("nested download".utf8)
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "nested-dl-\(UUID().uuidString)",
                isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("Downloads/app.ipa")
        let manager = DownloadManager(
            http: FakeHTTPClient(
                script: .stream(
                    chunks: [payload], total: Int64(payload.count))))
        let request = DownloadRequest(
            url: URL(string: "https://downloads.test/app.ipa")!,
            destination: destination,
            expectedSize: Int64(payload.count))
        let id = await manager.enqueue(request)
        try await wait(for: manager, id: id) {
            if case .finished = $0 { return true }
            if case .failed = $0 { return true }
            return false
        }
        XCTAssertEqual(try Data(contentsOf: destination), payload)
    }

    func testSizeMismatchFailsWithoutProducingAFile() async throws {
        let payload = Data("short".utf8)
        let manager = DownloadManager(
            http: FakeHTTPClient(
                script: .stream(
                    chunks: [payload], total: 99)))
        let transfer = await enqueue(manager, size: 99)
        try await wait(for: manager, id: transfer.id) {
            if case .failed = $0 { return true }
            return false
        }
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: transfer.destination.path),
            "a size mismatch never produces an IPA")
    }

    func testChecksumMismatchFailsWithoutProducingAFile() async throws {
        let payload = Data("tampered".utf8)
        let wrongChecksum = String(repeating: "0", count: 64)
        let manager = DownloadManager(
            http: FakeHTTPClient(
                script: .stream(
                    chunks: [payload], total: Int64(payload.count))))
        let transfer = await enqueue(manager, checksum: wrongChecksum)
        try await wait(for: manager, id: transfer.id) {
            if case .failed = $0 { return true }
            return false
        }
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: transfer.destination.path),
            "a checksum mismatch never produces an IPA")
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: partialFile(of: transfer).path),
            "the partial is removed so nothing pollutes the cache")
    }

    func testQueuePublishesStreamingProgressBeforeCompletion() async throws {
        let payload = Data("12345678".utf8)
        let fake = FakeHTTPClient(
            script: .stream(
                chunks: [Data(payload.prefix(4)), Data(payload.suffix(4))],
                total: Int64(payload.count)),
            delayNanoseconds: 400_000_000)
        let manager = DownloadManager(http: fake)
        let transfer = await enqueue(manager, size: Int64(payload.count))

        try await wait(for: manager, id: transfer.id) { state in
            guard case .running(let received, _) = state else { return false }
            return received >= 4
        }
        guard case .running(let received, let total)? = await manager.state(of: transfer.id) else {
            return XCTFail("transfer should publish running progress")
        }
        XCTAssertEqual(received, 4)
        XCTAssertEqual(total, Int64(payload.count))
        XCTAssertEqual(DownloadState.running(received: received, total: total).fraction, 0.5)

        try await wait(for: manager, id: transfer.id) {
            if case .finished = $0 { return true }
            return false
        }
    }

    func testContentLengthMismatchNeverFinalizesThePartial() async throws {
        let payload = Data("short body".utf8)
        let manager = DownloadManager(
            http: FakeHTTPClient(
                script: .stream(
                    chunks: [payload], total: Int64(payload.count),
                    headers: ["Content-Length": "999"])))
        let transfer = await enqueue(manager)
        try await wait(for: manager, id: transfer.id) {
            if case .failed = $0 { return true }
            return false
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: transfer.destination.path))
    }

    func testEmptySuccessfulResponseNeverCreatesACompletedDownload() async throws {
        let manager = DownloadManager(
            http: FakeHTTPClient(script: .stream(chunks: [], total: 0)))
        let transfer = await enqueue(manager)
        try await wait(for: manager, id: transfer.id) {
            if case .failed = $0 { return true }
            return false
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: transfer.destination.path))
    }

    func testUnsolicitedPartialResponseIsRejected() async throws {
        let payload = Data("partial".utf8)
        let manager = DownloadManager(
            http: FakeHTTPClient(
                script: .stream(
                    chunks: [payload], total: Int64(payload.count), status: 206,
                    headers: ["Content-Range": "bytes 0-6/20"])))
        let transfer = await enqueue(manager)
        try await wait(for: manager, id: transfer.id) {
            if case .failed = $0 { return true }
            return false
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: transfer.destination.path))
    }

    func testRetriesAreBoundedByTheConfiguredPolicy() async throws {
        let manager = DownloadManager(
            http: FakeHTTPClient(script: .refuse(.networkUnavailable("offline"))),
            retryPolicy: RetryPolicy(
                maxAttempts: 3, baseDelay: 0.001,
                maxDelay: 0.002))
        let transfer = await enqueue(manager)
        try await wait(for: manager, id: transfer.id) {
            if case .failed = $0 { return true }
            return false
        }

        let firstRetry = await manager.retry(transfer.id)
        XCTAssertTrue(firstRetry)
        try await wait(for: manager, id: transfer.id) {
            if case .failed = $0 { return true }
            return false
        }
        let secondRetry = await manager.retry(transfer.id)
        XCTAssertTrue(secondRetry)
        try await wait(for: manager, id: transfer.id) {
            if case .failed = $0 { return true }
            return false
        }
        let exhaustedRetry = await manager.retry(transfer.id)
        XCTAssertFalse(exhaustedRetry, "manual retries cannot exceed maxAttempts")
    }

    func testOversizeStreamFailsAndKeepsTheBudget() async throws {
        let chunks = [Data(repeating: 1, count: 6), Data(repeating: 2, count: 6)]
        let fake = FakeHTTPClient(script: .stream(chunks: chunks, total: 12))
        let manager = DownloadManager(http: fake)
        await manager.setByteLimit(10)
        let transfer = await enqueue(manager)
        try await wait(for: manager, id: transfer.id) {
            if case .failed = $0 { return true }
            return false
        }
        XCTAssertEqual(fake.receivedLimit, 10)
        XCTAssertFalse(FileManager.default.fileExists(atPath: transfer.destination.path))
    }

    func testCancelRemovesThePartialFile() async throws {
        let chunks = [Data(repeating: 9, count: 4), Data(repeating: 8, count: 4)]
        let fake = FakeHTTPClient(
            script: .stream(chunks: chunks, total: 8),
            delayNanoseconds: 400_000_000)
        let manager = DownloadManager(http: fake)
        let transfer = await enqueue(manager)
        try await wait(for: manager, id: transfer.id) {
            if case .running = $0 { return true }
            return false
        }
        // Wait until the first chunk has actually hit the partial
        // file, so the cancel is proven to delete a real file.
        let partial = partialFile(of: transfer)
        let deadline = Date().addingTimeInterval(5)
        while !FileManager.default.fileExists(atPath: partial.path),
            Date() < deadline
        {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: partial.path),
            "the first chunk must land before the cancel")
        await manager.cancel(transfer.id)
        try await wait(for: manager, id: transfer.id) {
            if case .cancelled = $0 { return true }
            return false
        }
        let cleanupDeadline = Date().addingTimeInterval(5)
        while FileManager.default.fileExists(atPath: partialFile(of: transfer).path),
            Date() < cleanupDeadline
        {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: partialFile(of: transfer).path),
            "cancel deletes the partial after the worker closes it")
        XCTAssertFalse(FileManager.default.fileExists(atPath: transfer.destination.path))
    }
}
