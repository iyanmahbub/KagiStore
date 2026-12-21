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
    }

    private let http: HTTPClient
    private let log: StoreLog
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

    public init(http: HTTPClient = URLSessionHTTPClient(), log: StoreLog = .shared) {
        self.http = http
        self.log = log
    }

    /// Adds a request to the queue and starts it when the queue is idle.
    @discardableResult
    public func enqueue(_ request: DownloadRequest) async -> UUID {
        jobs[request.id] = Job(request: request, state: .queued, task: nil)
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
        if current == id {
            current = nil
            pump()
        }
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
    public func retry(_ id: UUID) -> Bool {
        guard var job = jobs[id] else { return false }
        switch job.state {
        case .failed, .cancelled:
            break
        default:
            return false
        }
        removePartial(for: job.request)
        job.task = nil
        job.state = .queued
        jobs[id] = job
        if !order.contains(id) { order.append(id) }
        notify(job)
        pump()
        return true
    }

    /// Cancels a request and deletes its partial file.
    public func cancel(_ id: UUID) {
        guard var job = jobs[id] else { return }
        job.task?.cancel()
        job.state = .cancelled
        jobs[id] = job
        notify(job)
        removePartial(for: job.request)
        order.removeAll { $0 == id }
        observers[id] = nil
        if current == id {
            current = nil
        }
        pump()
    }

    /// Forgets every finished, cancelled, or failed job.
    public func clearFinished() {
        let removable = jobs.filter { _, job in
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
        let partialURL = partialFile(for: request)
        let existing = Self.fileSize(at: partialURL)

        var urlRequest = URLRequest(url: request.url)
        if existing > 0 {
            urlRequest.setValue("bytes=\(existing)-", forHTTPHeaderField: "Range")
        }

        setState(.running(received: existing, total: request.expectedSize ?? existing),
                 for: request.id)

        do {
            let sink = try DownloadSink(path: partialURL.path, resumeFrom: existing)
            defer { sink.close() }

            let response = try await http.bytes(for: urlRequest,
                                                limit: byteLimit) { chunk, _, _ in
                // URLSession delivers chunks of one task serially, so the
                // sink's in-order writes reconstruct the exact body.
                sink.write(chunk)
            }

            guard (200..<300).contains(response.statusCode) || response.statusCode == 206 else {
                throw StoreError.httpStatus(code: response.statusCode,
                                            url: request.url.absoluteString)
            }

            setState(.verifying, for: request.id)
            let finalURL = try finalize(partial: partialURL, request: request,
                                        received: sink.received)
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

        if current == request.id {
            current = nil
            pump()
        }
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
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: partial, to: destination)
        return destination
    }

    private func setState(_ state: DownloadState, for id: UUID) {
        guard var job = jobs[id] else { return }
        // Never let a late transition walk a job backwards out of a state the
        // user explicitly chose (pause/cancel).
        switch (job.state, state) {
        case (.paused, .running), (.paused, .failed), (.cancelled, _):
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

    private func removePartial(for request: DownloadRequest) {
        try? FileManager.default.removeItem(at: partialFile(for: request))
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
    private(set) var received: Int64

    init(path: String, resumeFrom: Int64) throws {
        let manager = FileManager.default
        if resumeFrom == 0 || !manager.fileExists(atPath: path) {
            manager.createFile(atPath: path, contents: nil)
        }
        self.handle = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
        self.received = 0
        if resumeFrom > 0 {
            _ = try handle.seekToEnd()
            self.received = resumeFrom
        }
    }

    func write(_ data: Data) {
        lock.lock()
        defer { lock.unlock() }
        try? handle.write(contentsOf: data)
        received += Int64(data.count)
    }

    func close() {
        lock.lock()
        defer { lock.unlock() }
        try? handle.close()
    }
}
