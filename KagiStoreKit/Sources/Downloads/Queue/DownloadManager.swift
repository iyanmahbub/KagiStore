import Foundation

/// Lifecycle of one download in the queue.
public enum DownloadState: Equatable, Sendable, Codable {
    case queued
    case running(received: Int64, total: Int64?)
    case paused(received: Int64, total: Int64?)
    case verifying
    case finished(URL)
    case failed(String)
    case cancelled

    /// Fractional progress in `0...1` when the total size is known.
    public var fraction: Double? {
        switch self {
        case .running(let received, let total), .paused(let received, let total):
            guard let total, total > 0 else { return nil }
            return min(1, Double(received) / Double(total))
        case .verifying, .finished:
            return 1
        case .queued, .failed, .cancelled:
            return nil
        }
    }

    public var isActive: Bool {
        switch self {
        case .queued, .running: return true
        default: return false
        }
    }
}

/// A unit of work for the download queue.
public struct DownloadRequest: Identifiable, Hashable, Sendable, Codable {
    public let id: UUID
    public let url: URL
    public let destination: URL
    /// Lowercase hex SHA-256 the body must match, when known.
    public let expectedChecksum: String?
    /// Expected size in bytes, when known from the feed.
    public let expectedSize: Int64?
    /// File name used for the completed download.
    public let suggestedName: String

    public init(id: UUID = UUID(), url: URL, destination: URL,
                expectedChecksum: String? = nil, expectedSize: Int64? = nil,
                suggestedName: String? = nil) {
        self.id = id
        self.url = url
        self.destination = destination
        self.expectedChecksum = expectedChecksum
        self.expectedSize = expectedSize
        self.suggestedName = suggestedName ?? url.lastPathComponent
    }
}

/// A resumable, verifiable download queue.
///
/// The queue runs one transfer at a time so progress stays legible. Each
/// transfer writes to a hidden partial file and only moves it into place
/// after size and checksum checks pass, so a failed download never pollutes
/// the package cache. Pausing resumes with a `Range` request from the bytes
/// already on disk.
public actor DownloadManager {
    private struct Job {
        let request: DownloadRequest
        var state: DownloadState
        var task: Task<Void, Never>?
        var attempts: Int
    }

    private let http: HTTPClient
    private let log: StoreLog
    private let retryPolicy: RetryPolicy
    private var jobs: [UUID: Job] = [:]
    private var order: [UUID] = []
    private var current: UUID?
    private var observers: [UUID: @Sendable (DownloadRequest, DownloadState) -> Void] = [:]
    /// Refuse transfers larger than this many bytes; `nil` disables the
    /// guard. The two-gigabyte default matches the practical ceiling for
    /// on-device installs.
    private var byteLimit: Int64?

    public static let defaultByteLimit: Int64 = 2_000_000_000

    /// Updates the size guard applied to subsequent transfers.
    public func setByteLimit(_ limit: Int64?) {
        byteLimit = limit
    }

    public init(http: HTTPClient = URLSessionHTTPClient(), log: StoreLog = .shared,
                retryPolicy: RetryPolicy = RetryPolicy()) {
        self.http = http
        self.log = log
        self.retryPolicy = retryPolicy
    }

    /// Adds a request to the queue and starts it when the queue is idle.
    @discardableResult
    public func enqueue(_ request: DownloadRequest) async -> UUID {
        guard !jobs.keys.contains(request.id) else { return request.id }
        jobs[request.id] = Job(request: request, state: .queued, task: nil,
                               attempts: 1)
        if !order.contains(request.id) {
            order.append(request.id)
        }
        pump()
        return request.id
    }

    /// Observes state changes for one request. The closure runs off the main
    /// actor; hop to `MainActor` inside if the update touches UI.
    public func observe(_ id: UUID,
                        _ handler: @escaping @Sendable (DownloadRequest, DownloadState) -> Void) {
        observers[id] = handler
        if let job = jobs[id] {
            handler(job.request, job.state)
        }
    }

    /// Stops observing a request.
    public func stopObserving(_ id: UUID) {
        observers[id] = nil
    }

    /// Current state of a request, if it is still tracked.
    public func state(of id: UUID) -> DownloadState? {
        jobs[id]?.state
    }

    /// Snapshot of the whole queue, oldest first.
    public func snapshot() -> [(DownloadRequest, DownloadState)] {
        order.compactMap { id in
            jobs[id].map { ($0.request, $0.state) }
        }
    }

    /// Pauses an active transfer, keeping the partial file for resume.
    public func pause(_ id: UUID) {
        guard var job = jobs[id], case .running(let received, let total) = job.state else { return }
        job.task?.cancel()
        job.state = .paused(received: received, total: total)
        jobs[id] = job
        notify(job)
        // Keep the serial slot until the cancelled transfer has unwound; a
        // rapid resume must not race a second writer against the same partial.
    }

    /// Resumes a paused transfer from its partial file.
    public func resume(_ id: UUID) {
        guard var job = jobs[id], case .paused = job.state else { return }
        job.state = .queued
        jobs[id] = job
        notify(job)
        pump()
    }

    /// Retries a failed or cancelled request from a clean partial file. A
    /// retry deliberately restarts from byte zero instead of trusting an
    /// interrupted server's Range semantics.
    @discardableResult
    public func retry(_ id: UUID) async -> Bool {
        guard current != id, var job = jobs[id] else { return false }
        switch job.state {
        case .failed, .cancelled:
            break
        default:
            return false
        }
        guard retryPolicy.shouldRetry(attempt: job.attempts),
              let delay = retryPolicy.delay(beforeAttempt: job.attempts) else {
            return false
        }
        if delay > 0 {
            do {
                try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            } catch {
                return false
            }
        }
        guard current != id, var ready = jobs[id] else { return false }
        switch ready.state {
        case .failed, .cancelled:
            break
        default:
            return false
        }
        guard removePartial(for: ready.request) else { return false }
        ready.task = nil
        ready.attempts += 1
        ready.state = .queued
        jobs[id] = ready
        notify(ready)
        if !order.contains(id) { order.append(id) }
        pump()
        return true
    }

    /// Cancels a request and deletes its partial file.
    public func cancel(_ id: UUID) {
        guard var job = jobs[id] else { return }
        switch job.state {
        case .queued, .running, .paused, .verifying:
            break
        case .finished, .failed, .cancelled:
            return
        }
        job.task?.cancel()
        job.state = .cancelled
        jobs[id] = job
        notify(job)
        order.removeAll { $0 == id }
        if current != id {
            removePartial(for: job.request)
            observers[id] = nil
            pump()
        }
        // A running worker keeps the queue slot and partial-file ownership
        // until its cancellation handler has returned to `run`.
    }

    /// Forgets every finished, cancelled, or failed job.
    public func clearFinished() {
        let removable = jobs.filter { id, job in
            guard current != id else { return false }
            switch job.state {
            case .finished, .failed, .cancelled: return true
            default: return false
            }
        }.keys
        for id in removable {
            jobs[id] = nil
            observers[id] = nil
            order.removeAll { $0 == id }
        }
    }

    // MARK: - Queue mechanics

    private func pump() {
        guard current == nil else { return }
        guard let nextID = order.first(where: { jobs[$0]?.state == .queued }) else { return }
        current = nextID
        guard var job = jobs[nextID] else { return }
        let request = job.request
        job.task = Task { [weak self] in
            await self?.run(request)
        }
        jobs[nextID] = job
    }

    private func run(_ request: DownloadRequest) async {
        if case .cancelled? = jobs[request.id]?.state {
            finishWorker(for: request)
            return
        }
        let partialURL = partialFile(for: request)
        let existing = Self.fileSize(at: partialURL)

        setState(.running(received: existing, total: request.expectedSize ?? existing),
                 for: request.id)

        do {
            guard request.url.scheme?.lowercased() == "https",
                  request.url.host != nil, request.url.user == nil,
                  request.url.password == nil else {
                throw StoreError.preconditionFailed(
                    "Downloads must use an HTTPS URL without embedded credentials.")
            }
            var transfer = try await fetch(request, partialURL: partialURL,
                                           resumeFrom: existing)
            if existing > 0,
               !Self.isValidRangeResponse(transfer.response, startingAt: existing) {
                // The server ignored Range or returned an untrustworthy
                // Content-Range. Restart cleanly rather than joining unrelated bytes.
                try removePartialFile(at: partialURL)
                transfer = try await fetch(request, partialURL: partialURL,
                                           resumeFrom: 0)
            }

            try Task.checkCancellation()
            let response = transfer.response
            guard response.url?.scheme?.lowercased() == "https",
                  response.url?.host != nil,
                  response.url?.user == nil,
                  response.url?.password == nil else {
                throw StoreError.preconditionFailed(
                    "The download redirected away from a credential-free HTTPS URL.")
            }
            guard (200..<300).contains(response.statusCode) || response.statusCode == 206 else {
                throw StoreError.httpStatus(code: response.statusCode,
                                            url: request.url.absoluteString)
            }

            setState(.verifying, for: request.id)
            let finalURL = try finalize(partial: partialURL, request: request,
                                        received: transfer.received)
            setState(.finished(finalURL), for: request.id)
            log.info("downloads", "Finished \(request.suggestedName)")
        } catch {
            // pause()/cancel() may already have moved this job to a terminal
            // or suspended state while the transfer was tearing down.
            switch jobs[request.id]?.state {
            case .paused?, .cancelled?:
                break
            default:
                setState(.failed(error.localizedDescription), for: request.id)
                log.error("downloads",
                          "Failed \(request.suggestedName): \(error.localizedDescription)")
            }
        }

        finishWorker(for: request)
    }

    private func finishWorker(for request: DownloadRequest) {
        guard current == request.id else { return }
        if case .cancelled? = jobs[request.id]?.state {
            removePartial(for: request)
            observers[request.id] = nil
        }
        current = nil
        pump()
    }

    private func fetch(_ request: DownloadRequest, partialURL: URL,
                       resumeFrom: Int64) async throws
        -> (response: HTTPURLResponse, received: Int64) {
        var urlRequest = URLRequest(url: request.url)
        if resumeFrom > 0 {
            urlRequest.setValue("bytes=\(resumeFrom)-", forHTTPHeaderField: "Range")
        }
        let sink = try DownloadSink(path: partialURL.path, resumeFrom: resumeFrom)
        defer { sink.closeIgnoringError() }
        let response = try await http.bytes(for: urlRequest, limit: byteLimit) {
            chunk, _, _ in
            // URLSession delivers chunks serially; the sink also locks its
            // write and records I/O errors for the awaited caller to surface.
            sink.write(chunk)
        }
        try sink.close()
        try sink.throwIfWriteFailed()
        return (response, sink.receivedBytes)
    }

    private func removePartialFile(at url: URL) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try FileManager.default.removeItem(at: url)
    }

    private static func isValidRangeResponse(_ response: HTTPURLResponse,
                                             startingAt offset: Int64) -> Bool {
        guard response.statusCode == 206,
              let header = response.value(forHTTPHeaderField: "Content-Range"),
              header.lowercased().hasPrefix("bytes ") else { return false }
        let fields = header.dropFirst("bytes ".count)
            .split(separator: "/", omittingEmptySubsequences: false)
        guard fields.count == 2 else { return false }
        let bounds = fields[0].split(separator: "-", omittingEmptySubsequences: false)
        guard bounds.count == 2,
              let start = Int64(bounds[0]),
              let end = Int64(bounds[1]),
              start == offset, end >= start else { return false }
        if fields[1] != "*", let total = Int64(fields[1]) {
            return total > end
        }
        return fields[1] == "*"
    }

    private func finalize(partial: URL, request: DownloadRequest,
                          received: Int64) throws -> URL {
        if let expected = request.expectedSize, expected > 0, received != expected {
            removePartial(for: request)
            throw StoreError.checksumMismatch(expected: "\(expected) bytes",
                                              actual: "\(received) bytes")
        }

        if let expectedChecksum = request.expectedChecksum {
            let handle = try FileHandle(forReadingFrom: partial)
            defer { try? handle.close() }
            var hasher = SHA256()
            while true {
                let chunk = try handle.read(upToCount: 1024 * 1024) ?? Data()
                if chunk.isEmpty { break }
                hasher.process(chunk)
            }
            let actual = hasher.finalize().hexEncodedString
            guard actual.lowercased() == expectedChecksum.lowercased() else {
                removePartial(for: request)
                throw StoreError.checksumMismatch(expected: expectedChecksum, actual: actual)
            }
        }

        let destination = request.destination
        let manager = FileManager.default
        try manager.createDirectory(at: destination.deletingLastPathComponent(),
                                    withIntermediateDirectories: true)
        if manager.fileExists(atPath: destination.path) {
            _ = try manager.replaceItemAt(destination, withItemAt: partial)
        } else {
            try manager.moveItem(at: partial, to: destination)
        }
        return destination
    }

    private func setState(_ state: DownloadState, for id: UUID) {
        guard var job = jobs[id] else { return }
        // Never let a late transition walk a job backwards out of a state the
        // user explicitly chose (pause/cancel).
        switch (job.state, state) {
        case (.paused, _), (.cancelled, _):
            return
        default:
            break
        }
        // Progress must be monotonic even if notifications arrive reordered.
        if case .running(let oldReceived, _) = job.state,
           case .running(let newReceived, _) = state,
           newReceived < oldReceived {
            return
        }
        job.state = state
        jobs[id] = job
        notify(job)
    }

    private func notify(_ job: Job) {
        observers[job.request.id]?(job.request, job.state)
    }

    private func partialFile(for request: DownloadRequest) -> URL {
        request.destination
            .deletingLastPathComponent()
            .appendingPathComponent(".\(request.id.uuidString).part")
    }

    @discardableResult
    private func removePartial(for request: DownloadRequest) -> Bool {
        let url = partialFile(for: request)
        guard FileManager.default.fileExists(atPath: url.path) else { return true }
        do {
            try FileManager.default.removeItem(at: url)
            return true
        } catch {
            log.notice("downloads", "Temporary partial file could not be removed.")
            return false
        }
    }

    private static func fileSize(at url: URL) -> Int64 {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes?[.size] as? Int64) ?? 0
    }
}

/// Thread-safe append-only file writer used by the download queue.
///
/// `URLSession` calls the byte callback serially for a single task, and the
/// lock additionally protects the counters if that ever changes.
private final class DownloadSink: @unchecked Sendable {
    private let lock = NSLock()
    private let handle: FileHandle
    private var receivedStorage: Int64
    private var writeError: (any Error)?
    private var isClosed = false

    init(path: String, resumeFrom: Int64) throws {
        let manager = FileManager.default
        let fileURL = URL(fileURLWithPath: path)
        try manager.createDirectory(at: fileURL.deletingLastPathComponent(),
                                    withIntermediateDirectories: true)
        if resumeFrom == 0 {
            if manager.fileExists(atPath: path) {
                try manager.removeItem(at: fileURL)
            }
            guard manager.createFile(atPath: path, contents: nil) else {
                throw CocoaError(.fileWriteUnknown)
            }
        } else {
            let values = try fileURL.resourceValues(
                forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else {
                throw CocoaError(.fileReadInvalidFileName)
            }
        }
        self.handle = try FileHandle(forWritingTo: fileURL)
        self.receivedStorage = 0
        if resumeFrom > 0 {
            let end = try handle.seekToEnd()
            guard end == UInt64(resumeFrom) else {
                try handle.close()
                throw CocoaError(.fileReadCorruptFile)
            }
            self.receivedStorage = resumeFrom
        }
    }

    var receivedBytes: Int64 {
        lock.lock()
        defer { lock.unlock() }
        return receivedStorage
    }

    func write(_ data: Data) {
        lock.lock()
        defer { lock.unlock() }
        guard writeError == nil, !isClosed else { return }
        do {
            try handle.write(contentsOf: data)
            receivedStorage += Int64(data.count)
        } catch {
            writeError = error
        }
    }

    func throwIfWriteFailed() throws {
        lock.lock()
        let error = writeError
        lock.unlock()
        if let error { throw error }
    }

    func close() throws {
        lock.lock()
        defer { lock.unlock() }
        guard !isClosed else { return }
        isClosed = true
        try handle.close()
    }

    func closeIgnoringError() {
        try? close()
    }
}
