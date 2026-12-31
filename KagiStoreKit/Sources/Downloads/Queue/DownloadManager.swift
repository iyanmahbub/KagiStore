//
//  DownloadManager.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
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
    /// User-facing title and safe source attribution restored with the queue.
    public let displayTitle: String?
    public let libraryOrigin: LibraryEntry.Origin?
    public let sourceProvenance: LibraryEntry.SourceProvenance?
    public let releaseChannel: String?
    /// Expected package identity/version for source-backed update imports.
    /// These are validated after transfer by the IPA inspector, not trusted as
    /// evidence that the downloaded archive contains that identity.
    public let expectedBundleIdentifier: String?
    public let expectedVersion: String?

    public init(
        id: UUID = UUID(), url: URL, destination: URL,
        expectedChecksum: String? = nil, expectedSize: Int64? = nil,
        suggestedName: String? = nil, displayTitle: String? = nil,
        libraryOrigin: LibraryEntry.Origin? = nil,
        sourceProvenance: LibraryEntry.SourceProvenance? = nil,
        releaseChannel: String? = nil,
        expectedBundleIdentifier: String? = nil,
        expectedVersion: String? = nil
    ) {
        self.id = id
        self.url = url
        self.destination = destination
        self.expectedChecksum = expectedChecksum
        self.expectedSize = expectedSize
        self.suggestedName = suggestedName ?? url.lastPathComponent
        self.displayTitle = displayTitle
        self.libraryOrigin = libraryOrigin
        self.sourceProvenance = sourceProvenance
        self.releaseChannel = releaseChannel
        self.expectedBundleIdentifier = expectedBundleIdentifier
        self.expectedVersion = expectedVersion
    }

    private enum CodingKeys: String, CodingKey {
        case id, url, destination, expectedChecksum, expectedSize, suggestedName
        case displayTitle, libraryOrigin, sourceProvenance, releaseChannel
        case expectedBundleIdentifier, expectedVersion
    }

    /// Optional metadata was added after the initial queue schema. Decode it
    /// tolerantly so old queue/history payloads can still be migrated.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        url = try values.decode(URL.self, forKey: .url)
        destination = try values.decode(URL.self, forKey: .destination)
        expectedChecksum = try values.decodeIfPresent(String.self, forKey: .expectedChecksum)
        expectedSize = try values.decodeIfPresent(Int64.self, forKey: .expectedSize)
        suggestedName =
            try values.decodeIfPresent(String.self, forKey: .suggestedName)
            ?? url.lastPathComponent
        displayTitle = try values.decodeIfPresent(String.self, forKey: .displayTitle)
        libraryOrigin = try values.decodeIfPresent(LibraryEntry.Origin.self, forKey: .libraryOrigin)
        sourceProvenance = try values.decodeIfPresent(
            LibraryEntry.SourceProvenance.self, forKey: .sourceProvenance)
        releaseChannel = try values.decodeIfPresent(String.self, forKey: .releaseChannel)
        expectedBundleIdentifier = try values.decodeIfPresent(String.self, forKey: .expectedBundleIdentifier)
        expectedVersion = try values.decodeIfPresent(String.self, forKey: .expectedVersion)
    }
}

/// A resumable, verifiable download queue.
///
/// The queue runs one transfer at a time so progress stays legible. Each
/// transfer writes to a hidden partial file and only moves it into place
/// after size and checksum checks pass, so a failed download never pollutes
/// the package cache. Pausing resumes with a `Range` request only when a
/// strong ETag or Last-Modified validator can bind the partial to that resource; otherwise it restarts.
public actor DownloadManager {
    private struct ResumeValidator: Sendable {
        enum Kind: Sendable, Equatable { case entityTag, lastModified }
        let kind: Kind
        let value: String

        init?(kind: String?, value: String?) {
            guard let kind, let value, !value.isEmpty else { return nil }
            switch kind {
            case "etag": self.kind = .entityTag
            case "last-modified": self.kind = .lastModified
            default: return nil
            }
            self.value = value
        }

        init?(response: HTTPURLResponse) {
            if let etag = response.value(forHTTPHeaderField: "ETag")?.trimmingCharacters(in: .whitespacesAndNewlines),
                !etag.isEmpty, !etag.lowercased().hasPrefix("w/")
            {
                kind = .entityTag
                value = etag
            } else if let modified = response.value(forHTTPHeaderField: "Last-Modified")?
                .trimmingCharacters(in: .whitespacesAndNewlines), !modified.isEmpty
            {
                kind = .lastModified
                value = modified
            } else {
                return nil
            }
        }

        func apply(to request: inout URLRequest, resuming: Bool) {
            let field: String
            switch (kind, resuming) {
            case (.entityTag, true), (.lastModified, true): field = "If-Range"
            case (.entityTag, false): field = "If-Match"
            case (.lastModified, false): field = "If-Unmodified-Since"
            }
            request.setValue(value, forHTTPHeaderField: field)
        }

        func matches(_ response: HTTPURLResponse) -> Bool {
            let field = kind == .entityTag ? "ETag" : "Last-Modified"
            return response.value(forHTTPHeaderField: field) == value
        }
    }

    private struct Job {
        let request: DownloadRequest
        var state: DownloadState
        var task: Task<Void, Never>?
        var generation: UUID
        var attempts: Int
        var resumeValidator: ResumeValidator?
        var canResumePartial: Bool
        var persistedPartialSize: Int64?
    }

    private let http: HTTPClient
    private let log: StoreLog
    private let retryPolicy: RetryPolicy
    private let allowedRoot: URL?
    private var jobs: [UUID: Job] = [:]
    private var order: [UUID] = []
    private var current: UUID?
    private var observers: [UUID: @Sendable (DownloadRequest, DownloadState) -> Void] = [:]
    /// Refuse transfers larger than this many bytes; `nil` disables the
    /// guard. The two-gigabyte default matches the practical ceiling for
    /// on-device installs.
    private var byteLimit: Int64?
    private var persistence: PersistentDownloadQueue?
    private var persistedRecords: [UUID: PersistentDownloadQueue.Record] = [:]
    private var lastPersistenceAt = Date.distantPast

    public static let defaultByteLimit: Int64 = 2_000_000_000

    /// Updates the size guard applied to subsequent transfers.
    public func setByteLimit(_ limit: Int64?) {
        byteLimit = limit
    }

    /// Installs a durable queue store and restores only records whose exact
    /// UUID partial is a regular file of the recorded length with a validator.
    /// Anything ambiguous is re-queued from byte zero; the existing HTTPClient
    /// remains the only transport path and validates all resumed responses.
    public func restorePersistentQueue(from store: PersistentDownloadQueue) {
        guard jobs.isEmpty else { return }
        persistence = store
        let records = store.load()
        for record in records {
            let request = record.request
            if ["completed", "failed", "cancelled"].contains(record.state) {
                persistedRecords[request.id] = record
                continue
            }
            guard jobs[request.id] == nil else { continue }
            guard
                !jobs.values.contains(where: {
                    Self.hasSameAdmissionIdentity($0.request, request)
                })
            else { continue }
            let partial = partialFile(for: request)
            do { try validateOutputPaths(for: request, partialURL: partial) } catch { continue }
            let validator = ResumeValidator(kind: record.validatorKind, value: record.validatorValue)
            let values = try? partial.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            let exactLength = Int64(values?.fileSize ?? -1) == record.receivedBytes
            let digestMatches =
                exactLength
                && (record.partialDigest.map { saved in
                    (try? Self.partialDigest(at: partial)) == saved
                } ?? false)
            let safePartial =
                record.receivedBytes > 0 && validator != nil && digestMatches
                && values?.isRegularFile == true && values?.isSymbolicLink != true
            let restored = PersistentDownloadQueue.Record(
                request: request, createdAt: record.createdAt, updatedAt: Date(),
                receivedBytes: safePartial ? record.receivedBytes : 0,
                expectedBytes: record.expectedBytes,
                partialDigest: safePartial ? record.partialDigest : nil,
                validatorKind: safePartial ? record.validatorKind : nil,
                validatorValue: safePartial ? record.validatorValue : nil,
                state: "queued", retries: record.retries)
            persistedRecords[request.id] = restored
            jobs[request.id] = Job(
                request: request, state: .queued, task: nil, generation: UUID(),
                attempts: max(1, record.retries + 1),
                resumeValidator: safePartial ? validator : nil,
                canResumePartial: safePartial,
                persistedPartialSize: safePartial ? record.receivedBytes : nil)
            order.append(request.id)
        }
        persistQueue()
        pump()
    }

    /// Removes only aged, UUID-named partials in the app's downloads
    /// directory. Active queue entries and symlinks are never touched;
    /// partials from a prior process are not resumed without their original
    /// request and are discarded after the retention window.
    @discardableResult
    public func cleanStalePartials(
        in directory: URL,
        olderThan age: TimeInterval,
        now: Date = Date()
    ) throws -> Int {
        guard directory.isFileURL, age >= 0 else {
            throw StoreError.preconditionFailed("The partial cleanup directory or age is invalid.")
        }
        let root = directory.standardizedFileURL
        if let allowedRoot {
            let allowed = allowedRoot.resolvingSymlinksInPath().standardizedFileURL
            let prefix = allowed.path == "/" ? "/" : allowed.path + "/"
            guard root.path.hasPrefix(prefix) else {
                throw StoreError.preconditionFailed(
                    "Partial cleanup must remain inside the app workspace.")
            }
        }
        guard FileManager.default.fileExists(atPath: root.path) else { return 0 }
        let rootValues = try root.resourceValues(
            forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard rootValues.isDirectory == true, rootValues.isSymbolicLink != true else {
            throw StoreError.preconditionFailed("The partial cleanup directory is unsafe.")
        }
        let activeIDs = Set(
            jobs.values.compactMap { job -> UUID? in
                switch job.state {
                case .queued, .running, .paused, .verifying: return job.request.id
                case .finished, .failed, .cancelled: return nil
                }
            })
        let cutoff = now.addingTimeInterval(-age)
        let files = try FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [
                .isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey,
            ])
        var removed = 0
        for file in files {
            let name = file.lastPathComponent
            guard name.hasPrefix("."), name.hasSuffix(".part"),
                let id = UUID(uuidString: String(name.dropFirst().dropLast(5))),
                !activeIDs.contains(id)
            else { continue }
            let values = try file.resourceValues(forKeys: [
                .isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey,
            ])
            guard values.isRegularFile == true, values.isSymbolicLink != true,
                let modified = values.contentModificationDate,
                modified < cutoff
            else { continue }
            try FileManager.default.removeItem(at: file)
            removed += 1
        }
        return removed
    }

    public init(
        http: HTTPClient = URLSessionHTTPClient(), log: StoreLog = .shared,
        retryPolicy: RetryPolicy = RetryPolicy(),
        allowedRoot: URL? = nil
    ) {
        self.http = http
        self.log = log
        self.retryPolicy = retryPolicy
        self.allowedRoot = allowedRoot?.standardizedFileURL
    }

    /// Adds a request to the queue and starts it when the queue is idle.
    @discardableResult
    public func enqueue(_ request: DownloadRequest) async -> UUID {
        guard !jobs.keys.contains(request.id) else { return request.id }
        // A repeated tap can reserve a different collision-safe destination
        // before it reaches this actor. Collapse identical source/release
        // requests here so only one transfer and one Library handoff exist.
        if let duplicate = jobs.values.first(where: {
            Self.hasSameAdmissionIdentity($0.request, request)
        }) {
            return duplicate.request.id
        }
        // Refuse before a single byte moves. The row is still created so the
        // reason is visible where the user started the download, but it lands
        // in `.failed` rather than `.queued`: an unverified package is never
        // reported as a completed one.
        switch DownloadIntegrityPolicy.standard.verdict(for: request) {
        case .refused(let refusal):
            jobs[request.id] = Job(
                request: request, state: .failed(refusal.detail), task: nil,
                generation: UUID(), attempts: 1, resumeValidator: nil,
                canResumePartial: false, persistedPartialSize: nil)
            if !order.contains(request.id) {
                order.append(request.id)
            }
            return request.id
        case .admitted:
            break
        }
        jobs[request.id] = Job(
            request: request, state: .queued, task: nil, generation: UUID(),
            attempts: 1, resumeValidator: nil, canResumePartial: false,
            persistedPartialSize: nil)
        if !order.contains(request.id) {
            order.append(request.id)
        }
        pump()
        return request.id
    }

    /// Observes state changes for one request. The closure runs off the main
    /// actor; hop to `MainActor` inside if the update touches UI.
    public func observe(
        _ id: UUID,
        _ handler: @escaping @Sendable (DownloadRequest, DownloadState) -> Void
    ) {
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
        job.canResumePartial = true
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
            let delay = retryPolicy.delay(beforeAttempt: job.attempts)
        else {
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
        ready.resumeValidator = nil
        ready.canResumePartial = false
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
            if let job = jobs[id] {
                _ = removePartial(for: job.request)
            }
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
        let generation = UUID()
        job.generation = generation
        job.task = Task { [weak self] in
            await self?.run(request, generation: generation)
        }
        jobs[nextID] = job
    }

    private func run(_ request: DownloadRequest, generation: UUID) async {
        guard jobs[request.id]?.generation == generation else { return }
        if case .cancelled? = jobs[request.id]?.state {
            finishWorker(for: request, generation: generation)
            return
        }
        let partialURL = partialFile(for: request)
        do {
            try validateOutputPaths(for: request, partialURL: partialURL)
        } catch {
            setState(.failed(error.localizedDescription), for: request.id, generation: generation)
            finishWorker(for: request, generation: generation)
            return
        }
        guard let initialJob = jobs[request.id] else {
            finishWorker(for: request, generation: generation)
            return
        }
        var existing = initialJob.canResumePartial ? Self.fileSize(at: partialURL) : 0
        if let expectedPartialSize = initialJob.persistedPartialSize,
            existing != expectedPartialSize
        {
            existing = 0
            try? removePartialFile(at: partialURL)
            if var job = jobs[request.id] {
                job.canResumePartial = false
                job.resumeValidator = nil
                job.persistedPartialSize = nil
                jobs[request.id] = job
            }
        }
        if existing > 0, initialJob.resumeValidator == nil {
            // A partial without a validator cannot be safely joined to a later
            // representation. Restart rather than guessing that the URL is immutable.
            try? removePartialFile(at: partialURL)
            existing = 0
            log.notice(
                "downloads",
                "Restarting the paused transfer because the server has no safe resume validator.")
        }

        setState(
            .running(received: existing, total: request.expectedSize),
            for: request.id, generation: generation)

        do {
            guard request.url.scheme?.lowercased() == "https",
                request.url.host != nil, request.url.user == nil,
                request.url.password == nil
            else {
                throw StoreError.preconditionFailed(
                    "Downloads must use an HTTPS URL without embedded credentials.")
            }
            if let expectedSize = request.expectedSize, expectedSize < 0 {
                throw StoreError.preconditionFailed("The expected download size is invalid.")
            }
            if let byteLimit, request.expectedSize.map({ $0 > byteLimit }) == true {
                throw StoreError.downloadTooLarge(limit: byteLimit)
            }
            if let byteLimit, existing > byteLimit {
                try removePartialFile(at: partialURL)
                throw StoreError.downloadTooLarge(limit: byteLimit)
            }
            if existing == 0, jobs[request.id]?.resumeValidator == nil {
                await discoverResumeValidator(for: request, generation: generation)
                try Task.checkCancellation()
            }

            var transfer: (response: HTTPURLResponse, received: Int64)
            do {
                transfer = try await fetch(
                    request, partialURL: partialURL,
                    resumeFrom: existing, validator: jobs[request.id]?.resumeValidator,
                    generation: generation)
            } catch {
                // Some servers reject a stale If-Range/Range request with
                // 412 or 416 instead of returning a full 200 response. Discard
                // the prefix and make one clean request; never append it to a
                // possibly changed representation.
                let validatorWasUsed = jobs[request.id]?.resumeValidator != nil
                guard
                    Self.shouldRestartWithoutPartial(
                        after: error, hadPartial: existing > 0,
                        hadValidator: validatorWasUsed)
                else { throw error }
                try removePartialFile(at: partialURL)
                if var job = jobs[request.id] {
                    job.resumeValidator = nil
                    job.canResumePartial = false
                    job.persistedPartialSize = nil
                    jobs[request.id] = job
                }
                transfer = try await fetch(
                    request, partialURL: partialURL,
                    resumeFrom: 0, validator: nil, generation: generation)
                existing = 0
            }
            var resumed =
                existing > 0
                && Self.isValidRangeResponse(
                    transfer.response, startingAt: existing,
                    received: transfer.received, expectedSize: request.expectedSize,
                    validator: jobs[request.id]?.resumeValidator)
            if existing > 0, !resumed {
                // A partial response is usable only when its range and body
                // length describe exactly the requested continuation.
                try removePartialFile(at: partialURL)
                if var job = jobs[request.id] {
                    job.resumeValidator = nil
                    job.canResumePartial = false
                    jobs[request.id] = job
                }
                transfer = try await fetch(
                    request, partialURL: partialURL,
                    resumeFrom: 0, validator: nil, generation: generation)
                resumed = false
            }
            if !resumed {
                try Self.validateFullResponse(
                    transfer.response, received: transfer.received,
                    expectedSize: request.expectedSize)
            }

            try Task.checkCancellation()
            let response = transfer.response
            guard response.url?.scheme?.lowercased() == "https",
                response.url?.host != nil,
                response.url?.user == nil,
                response.url?.password == nil
            else {
                throw StoreError.preconditionFailed(
                    "The download redirected away from a credential-free HTTPS URL.")
            }
            guard (200..<300).contains(response.statusCode) || response.statusCode == 206 else {
                throw StoreError.httpStatus(
                    code: response.statusCode,
                    url: request.url.absoluteString)
            }

            setState(.verifying, for: request.id, generation: generation)
            let finalURL = try finalize(
                partial: partialURL, request: request,
                received: transfer.received)
            setState(.finished(finalURL), for: request.id, generation: generation)
            log.info("downloads", "Transfer completed after response and package integrity checks.")
        } catch {
            // pause()/cancel() may already have moved this job to a terminal
            // or suspended state while the transfer was tearing down.
            switch jobs[request.id]?.state {
            case .paused?, .cancelled?:
                break
            default:
                _ = removePartial(for: request)
                let message = Self.safeFailureMessage(for: error)
                setState(.failed(message), for: request.id, generation: generation)
                // Network errors can include the complete signed retrieval URL.
                // Keep logs useful without ever recording transport details.
                log.error("downloads", "Download failed: \(message)")
            }
        }

        finishWorker(for: request, generation: generation)
    }

    private func finishWorker(for request: DownloadRequest, generation: UUID) {
        guard current == request.id, jobs[request.id]?.generation == generation else { return }
        if case .cancelled? = jobs[request.id]?.state {
            removePartial(for: request)
            observers[request.id] = nil
        }
        current = nil
        pump()
    }

    private func fetch(
        _ request: DownloadRequest, partialURL: URL,
        resumeFrom: Int64, validator: ResumeValidator?, generation: UUID
    ) async throws
        -> (response: HTTPURLResponse, received: Int64)
    {
        var urlRequest = URLRequest(url: request.url)
        if resumeFrom > 0 {
            urlRequest.setValue("bytes=\(resumeFrom)-", forHTTPHeaderField: "Range")
        }
        validator?.apply(to: &urlRequest, resuming: resumeFrom > 0)
        let sink = try DownloadSink(path: partialURL.path, resumeFrom: resumeFrom)
        defer { sink.closeIgnoringError() }
        let remainingLimit = byteLimit.map { max(0, $0 - resumeFrom) }
        let response = try await http.bytes(for: urlRequest, limit: remainingLimit) {
            [weak self] chunk, _, responseTotal in
            // URLSession delivers chunks serially; the sink also locks its
            // write and records I/O errors for the awaited caller to surface.
            sink.write(chunk)
            let received = sink.receivedBytes
            let total = request.expectedSize ?? responseTotal.map { $0 + resumeFrom }
            Task {
                await self?.reportProgress(
                    request.id, generation: generation, received: received, total: total)
            }
        }
        try sink.close()
        try sink.throwIfWriteFailed()
        return (response, sink.receivedBytes)
    }

    private func discoverResumeValidator(for request: DownloadRequest, generation: UUID) async {
        guard jobs[request.id]?.generation == generation,
            jobs[request.id]?.resumeValidator == nil
        else { return }
        do {
            var head = URLRequest(url: request.url)
            head.httpMethod = "HEAD"
            let response = try await http.metadata(for: head)
            guard (200..<300).contains(response.statusCode),
                let validator = ResumeValidator(response: response),
                var job = jobs[request.id], job.generation == generation
            else { return }
            job.resumeValidator = validator
            jobs[request.id] = job
            persistQueue(force: true)
        } catch {
            // A full transfer remains usable; pause/resume will restart from
            // byte zero if the origin cannot provide a representation validator.
        }
    }

    private func removePartialFile(at url: URL) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try FileManager.default.removeItem(at: url)
    }

    private static func isValidRangeResponse(
        _ response: HTTPURLResponse,
        startingAt offset: Int64,
        received: Int64,
        expectedSize: Int64?,
        validator: ResumeValidator?
    ) -> Bool {
        guard response.statusCode == 206, let validator, validator.matches(response),
            let header = response.value(forHTTPHeaderField: "Content-Range"),
            header.lowercased().hasPrefix("bytes ")
        else { return false }
        let fields = header.dropFirst("bytes ".count)
            .split(separator: "/", omittingEmptySubsequences: false)
        guard fields.count == 2 else { return false }
        let bounds = fields[0].split(separator: "-", omittingEmptySubsequences: false)
        guard bounds.count == 2,
            let start = Int64(bounds[0]),
            let end = Int64(bounds[1]),
            start == offset, end >= start
        else { return false }
        let responseBytes = received - offset
        guard responseBytes >= 0, end - start + 1 == responseBytes else { return false }
        if let contentLength = response.value(forHTTPHeaderField: "Content-Length") {
            guard let advertised = Int64(contentLength), advertised == responseBytes else {
                return false
            }
        }
        guard let total = Int64(fields[1]), end < Int64.max,
            total == end + 1
        else { return false }
        if let expectedSize, total != expectedSize { return false }
        return true
    }

    private static func shouldRestartWithoutPartial(
        after error: Error, hadPartial: Bool, hadValidator: Bool
    ) -> Bool {
        guard case StoreError.httpStatus(let code, _) = error else { return false }
        if code == 416 { return hadPartial }
        if code == 412 { return hadPartial || hadValidator }
        return false
    }

    /// Stable admission identity deliberately excludes the destination path:
    /// UI callers may reserve a new collision-safe name for the same source
    /// before the queue actor can recognize a repeated request.
    private static func hasSameAdmissionIdentity(
        _ lhs: DownloadRequest, _ rhs: DownloadRequest
    ) -> Bool {
        (lhs.url.absoluteString == rhs.url.absoluteString
            || (lhs.sourceProvenance != nil
                && lhs.sourceProvenance == rhs.sourceProvenance))
            && lhs.expectedChecksum?.lowercased() == rhs.expectedChecksum?.lowercased()
            && lhs.expectedSize == rhs.expectedSize
            && lhs.libraryOrigin == rhs.libraryOrigin
            && lhs.sourceProvenance == rhs.sourceProvenance
            && lhs.releaseChannel == rhs.releaseChannel
            && lhs.expectedBundleIdentifier == rhs.expectedBundleIdentifier
            && lhs.expectedVersion == rhs.expectedVersion
    }

    /// Converts transport errors into safe, actionable text. Do not display
    /// arbitrary localized network descriptions: they may contain signed URLs,
    /// credentials, or server-provided response text.
    private static func safeFailureMessage(for error: Error) -> String {
        if let storeError = error as? StoreError {
            switch storeError {
            case .httpStatus(let code, _):
                switch code {
                case 401, 403:
                    return "The server refused this package link. Refresh the source or provide a current authorized link, then retry."
                case 404, 410:
                    return "This package link is missing or expired. Refresh the source or release details, then retry."
                case 412, 416:
                    return
                        "The package changed or the server rejected its byte range. The partial was discarded; refresh the package link and retry."
                case 500...:
                    return "The package server is temporarily unavailable (HTTP \(code)). Check the source and retry shortly."
                default:
                    return "The package server returned HTTP \(code). Check the source link and retry."
                }
            case .checksumMismatch:
                return
                    "The downloaded bytes failed integrity validation. The incomplete package was discarded; refresh the source and retry."
            case .downloadTooLarge, .responseTooLarge:
                return "The package exceeded the configured download size limit. Choose a smaller package or review the size guard."
            case .networkUnavailable:
                return "The network interrupted the package download. Check connectivity, then retry."
            case .cancelled:
                return "The download was cancelled. Retry when ready."
            default:
                return "The package could not be safely downloaded. Review the source and retry."
            }
        }
        return "The network or local storage could not complete this download. Check available space and connectivity, then retry."
    }

    private static func validateFullResponse(
        _ response: HTTPURLResponse, received: Int64, expectedSize: Int64?
    ) throws {
        guard response.statusCode == 200 else {
            throw StoreError.httpStatus(
                code: response.statusCode, url: response.url?.absoluteString ?? "")
        }
        guard received > 0 else {
            throw StoreError.preconditionFailed("The download response was empty.")
        }
        if let contentLength = response.value(forHTTPHeaderField: "Content-Length") {
            guard let advertised = Int64(contentLength), advertised >= 0, advertised == received else {
                throw StoreError.checksumMismatch(
                    expected: "\(contentLength) response bytes",
                    actual: "\(received) received bytes")
            }
        }
        if let expectedSize, expectedSize >= 0, received > expectedSize {
            throw StoreError.checksumMismatch(
                expected: "\(expectedSize) bytes", actual: "\(received) bytes")
        }
    }

    private func finalize(
        partial: URL, request: DownloadRequest,
        received: Int64
    ) throws -> URL {
        if let expected = request.expectedSize, expected > 0, received != expected {
            removePartial(for: request)
            throw StoreError.checksumMismatch(
                expected: "\(expected) bytes",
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
        try manager.createDirectory(
            at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        guard !manager.fileExists(atPath: destination.path) else {
            throw StoreError.preconditionFailed(
                "A file appeared at the download destination; it was not overwritten.")
        }
        try manager.moveItem(at: partial, to: destination)
        return destination
    }

    private func reportProgress(
        _ id: UUID, generation: UUID, received: Int64, total: Int64?
    ) {
        guard var job = jobs[id], job.generation == generation, received >= 0,
            case .running(let previous, let previousTotal) = job.state,
            received >= previous
        else { return }
        let resolvedTotal = job.request.expectedSize ?? total ?? previousTotal
        let state = DownloadState.running(received: received, total: resolvedTotal)
        guard state != job.state else { return }
        job.state = state
        jobs[id] = job
        notify(job)
    }

    private func setState(_ state: DownloadState, for id: UUID, generation: UUID? = nil) {
        guard var job = jobs[id], generation == nil || job.generation == generation else { return }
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
            newReceived < oldReceived
        {
            return
        }
        job.state = state
        jobs[id] = job
        notify(job)
    }

    private func notify(_ job: Job) {
        observers[job.request.id]?(job.request, job.state)
        let force: Bool
        if case .running = job.state { force = false } else { force = true }
        persistQueue(force: force)
    }

    private func persistQueue(force: Bool = false) {
        guard let persistence else { return }
        let now = Date()
        guard force || now.timeIntervalSince(lastPersistenceAt) >= 1 else { return }
        lastPersistenceAt = now
        for (id, job) in jobs {
            guard job.request.url.query == nil, job.request.url.fragment == nil,
                job.request.url.user == nil, job.request.url.password == nil
            else {
                persistedRecords[id] = nil
                continue
            }
            let received: Int64
            let total: Int64?
            let stateName: String
            switch job.state {
            case .queued: received = job.persistedPartialSize ?? 0; total = job.request.expectedSize; stateName = "queued"
            case .running(let bytes, let value): received = bytes; total = value; stateName = "running"
            case .paused(let bytes, let value): received = bytes; total = value; stateName = "paused"
            case .verifying: received = 0; total = job.request.expectedSize; stateName = "verifying"
            case .finished(let url): received = Self.fileSize(at: url); total = received; stateName = "completed"
            case .failed:
                received = persistedRecords[id]?.receivedBytes ?? 0;
                total = persistedRecords[id]?.expectedBytes ?? job.request.expectedSize; stateName = "failed"
            case .cancelled:
                received = persistedRecords[id]?.receivedBytes ?? 0;
                total = persistedRecords[id]?.expectedBytes ?? job.request.expectedSize; stateName = "cancelled"
            }
            let validator = job.resumeValidator
            let validatorKind: String?
            if let validator { validatorKind = validator.kind == .entityTag ? "etag" : "last-modified" } else { validatorKind = nil }
            let old = persistedRecords[id]
            let partialDigest: String?
            if received > 0, stateName != "completed",
                Self.fileSize(at: partialFile(for: job.request)) == received,
                force || (old?.receivedBytes == received && old?.partialDigest != nil)
            {
                partialDigest = try? Self.partialDigest(at: partialFile(for: job.request))
            } else {
                partialDigest = nil
            }
            let failureClass: String?
            switch stateName {
            case "completed": failureClass = "completed"
            case "failed": failureClass = "transfer-failed"
            case "cancelled": failureClass = "user-cancelled"
            default: failureClass = nil
            }
            persistedRecords[id] = PersistentDownloadQueue.Record(
                request: job.request, createdAt: old?.createdAt ?? now, updatedAt: now,
                receivedBytes: received, expectedBytes: total,
                partialDigest: partialDigest,
                validatorKind: validatorKind ?? old?.validatorKind,
                validatorValue: validator?.value ?? old?.validatorValue,
                state: stateName, failureClassification: failureClass,
                retries: max(0, job.attempts - 1))
        }
        do { try persistence.save(Array(persistedRecords.values)) } catch {
            log.error("downloads", "Could not atomically save download queue metadata.")
        }
    }

    private func validateOutputPaths(
        for request: DownloadRequest,
        partialURL: URL
    ) throws {
        let destination = request.destination.standardizedFileURL
        guard destination.isFileURL,
            !request.destination.path.split(separator: "/").contains(".."),
            !destination.lastPathComponent.isEmpty,
            destination.lastPathComponent != ".",
            destination.lastPathComponent != "..",
            !destination.lastPathComponent.unicodeScalars.contains(where: {
                CharacterSet.controlCharacters.contains($0)
            })
        else {
            throw StoreError.preconditionFailed("The download destination path is invalid.")
        }

        if let allowedRoot {
            let root = allowedRoot.resolvingSymlinksInPath().standardizedFileURL
            let prefix = root.path == "/" ? "/" : root.path + "/"
            guard destination.path.hasPrefix(prefix) else {
                throw StoreError.preconditionFailed(
                    "The download destination must remain inside the app workspace.")
            }
            let relative = String(destination.path.dropFirst(prefix.count))
            let components = relative.split(separator: "/").map(String.init)
            guard !components.isEmpty else {
                throw StoreError.preconditionFailed("The workspace itself is not a file destination.")
            }
            var cursor = root
            for component in components.dropLast() {
                cursor.appendPathComponent(component, isDirectory: true)
                if FileManager.default.fileExists(atPath: cursor.path) {
                    let values = try cursor.resourceValues(
                        forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                    guard values.isDirectory == true, values.isSymbolicLink != true else {
                        throw StoreError.preconditionFailed(
                            "The download destination traverses a non-directory or symbolic link.")
                    }
                }
            }
        } else {
            let parent = destination.deletingLastPathComponent()
            if FileManager.default.fileExists(atPath: parent.path) {
                let values = try parent.resourceValues(
                    forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard values.isDirectory == true, values.isSymbolicLink != true else {
                    throw StoreError.preconditionFailed(
                        "The download destination directory is not a regular directory.")
                }
            }
        }

        let destinationValues = try? destination.resourceValues(
            forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard destinationValues?.isSymbolicLink != true else {
            throw StoreError.preconditionFailed(
                "The download destination is a symbolic link.")
        }
        if FileManager.default.fileExists(atPath: destination.path) {
            let values = try destination.resourceValues(
                forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else {
                throw StoreError.preconditionFailed(
                    "The existing download destination is not a regular file.")
            }
            throw StoreError.preconditionFailed(
                "A file already exists at the download destination; it will not be overwritten.")
        }
        let partialValues = try? partialURL.resourceValues(
            forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard partialValues?.isSymbolicLink != true else {
            throw StoreError.preconditionFailed(
                "The partial download path is a symbolic link.")
        }
        if FileManager.default.fileExists(atPath: partialURL.path) {
            let values = try partialURL.resourceValues(
                forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else {
                throw StoreError.preconditionFailed(
                    "The partial download path is not a regular file.")
            }
        }
    }

    private func partialFile(for request: DownloadRequest) -> URL {
        request.destination
            .deletingLastPathComponent()
            .appendingPathComponent(".\(request.id.uuidString).part")
    }

    private func hasSafeParent(_ parent: URL) -> Bool {
        guard parent.isFileURL else { return false }
        if let allowedRoot {
            let root = allowedRoot.resolvingSymlinksInPath().standardizedFileURL
            let directory = parent.standardizedFileURL
            let prefix = root.path == "/" ? "/" : root.path + "/"
            guard directory.path == root.path || directory.path.hasPrefix(prefix) else {
                return false
            }
            let relative =
                directory.path == root.path
                ? "" : String(directory.path.dropFirst(prefix.count))
            var cursor = root
            for component in relative.split(separator: "/") {
                cursor.appendPathComponent(String(component), isDirectory: true)
                guard FileManager.default.fileExists(atPath: cursor.path),
                    let values = try? cursor.resourceValues(
                        forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                    values.isDirectory == true, values.isSymbolicLink != true
                else {
                    return false
                }
            }
            return true
        }
        guard FileManager.default.fileExists(atPath: parent.path),
            let values = try? parent.resourceValues(
                forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        else { return false }
        return values.isDirectory == true && values.isSymbolicLink != true
    }

    @discardableResult
    private func removePartial(for request: DownloadRequest) -> Bool {
        let url = partialFile(for: request)
        guard FileManager.default.fileExists(atPath: url.path) else { return true }
        guard hasSafeParent(url.deletingLastPathComponent()) else {
            log.notice("downloads", "Temporary partial file was not removed because its parent path is unsafe.")
            return false
        }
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

    /// Hashes a checkpoint in bounded memory so same-size local mutation can
    /// never be mistaken for the original prefix during restart recovery.
    private static func partialDigest(at url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let data = try handle.read(upToCount: 64 * 1024), !data.isEmpty {
            hasher.process(data)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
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
        try manager.createDirectory(
            at: fileURL.deletingLastPathComponent(),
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
