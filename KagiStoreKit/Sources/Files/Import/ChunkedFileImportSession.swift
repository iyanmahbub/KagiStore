//
//  ChunkedFileImportSession.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Byte counters reported while a large file is staged into app-owned storage.
public struct FileImportProgress: Equatable, Sendable {
    public let bytesCopied: Int64
    public let totalBytes: Int64

    public init(bytesCopied: Int64, totalBytes: Int64) {
        self.bytesCopied = bytesCopied
        self.totalBytes = totalBytes
    }

    /// Fraction in `0...1`, or zero while the size is unknown.
    public var fraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1, max(0, Double(bytesCopied) / Double(totalBytes)))
    }
}

/// Lifecycle of one chunked import.
public enum FileImportState: Equatable, Sendable {
    case pending
    case running
    case paused
    case completed
    case cancelled
    case failed
}

/// Stages one regular file into app storage in bounded chunks so an import can pause, resume, or cancel.
///
/// While paused the session keeps only the partial copy and its byte offset. The source is reopened
/// through file coordination on resume, and the copy restarts from the beginning when the source
/// changed in the meantime, so two versions of a file are never spliced together.
public actor ChunkedFileImportSession {
    public static let defaultChunkSize = 1_048_576
    private static let minimumChunkSize = 4_096

    private struct StagingPaths {
        let temporary: URL
        let destination: URL
    }

    private let source: URL
    private let directory: URL
    private let preferredName: String?
    private let maximumSize: Int64?
    private let chunkSize: Int
    private let onProgress: (@Sendable (FileImportProgress) -> Void)?
    private let onStateChange: (@Sendable (FileImportState) -> Void)?
    private let control = ChunkedImportControl()
    private let worker = DispatchQueue(label: "file-import.chunked-copy", qos: .userInitiated)
    private var resumeContinuation: CheckedContinuation<Void, Never>?
    private var hasStarted = false

    public private(set) var state: FileImportState = .pending {
        didSet { onStateChange?(state) }
    }

    public init(
        source: URL,
        directory: URL,
        preferredName: String? = nil,
        maximumSize: Int64? = nil,
        chunkSize: Int = ChunkedFileImportSession.defaultChunkSize,
        onProgress: (@Sendable (FileImportProgress) -> Void)? = nil,
        onStateChange: (@Sendable (FileImportState) -> Void)? = nil
    ) {
        self.source = source
        self.directory = directory
        self.preferredName = preferredName
        self.maximumSize = maximumSize
        self.chunkSize = max(chunkSize, Self.minimumChunkSize)
        self.onProgress = onProgress
        self.onStateChange = onStateChange
    }

    /// Stops copying at the next chunk boundary. Safe to call from any thread.
    public nonisolated func pause() {
        control.requestPause()
    }

    /// Continues a paused import and does nothing while it is running. Safe to call from any thread.
    public nonisolated func resume() {
        control.clearPause()
        Task { await self.wake() }
    }

    /// Cancels the import and discards the partial copy. Safe to call from any thread.
    public nonisolated func cancel() {
        control.requestCancel()
        Task { await self.wake() }
    }

    /// Copies the file and returns the staged URL. A session runs once; create another to retry.
    public func run() async throws -> URL {
        guard !hasStarted else {
            throw SecurityScopedFileCopier.CopyError.stagingFailed("This import has already been started.")
        }
        hasStarted = true
        return try await withTaskCancellationHandler {
            try await performImport()
        } onCancel: {
            self.cancel()
        }
    }

    private func wake() {
        resumeContinuation?.resume()
        resumeContinuation = nil
    }

    private func performImport() async throws -> URL {
        guard source.isFileURL else {
            state = .failed
            throw SecurityScopedFileCopier.CopyError.notLocalFile
        }
        let hasScope = source.startAccessingSecurityScopedResource()
        defer { if hasScope { source.stopAccessingSecurityScopedResource() } }
        let staging: StagingPaths
        do {
            staging = try prepareStaging()
        } catch {
            state = .failed
            throw error
        }
        do {
            let destination = try await copyUntilFinished(staging)
            state = .completed
            return destination
        } catch is CancellationError {
            try? FileManager.default.removeItem(at: staging.temporary)
            state = .cancelled
            throw CancellationError()
        } catch {
            try? FileManager.default.removeItem(at: staging.temporary)
            state = .failed
            throw error
        }
    }

    private func prepareStaging() throws -> StagingPaths {
        let fileManager = FileManager.default
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            throw SecurityScopedFileCopier.CopyError.stagingFailed(error.localizedDescription)
        }
        if (try? source.resourceValues(forKeys: [.isUbiquitousItemKey]).isUbiquitousItem) == true {
            do {
                try fileManager.startDownloadingUbiquitousItem(at: source)
            } catch {
                throw SecurityScopedFileCopier.CopyError.coordinationFailed(
                    SecurityScopedFileCopier.errorDetail(error)
                )
            }
        }
        let safeName = URL(fileURLWithPath: preferredName ?? source.lastPathComponent).lastPathComponent
        return StagingPaths(
            temporary: directory.appendingPathComponent(".\(UUID().uuidString).importing"),
            destination: directory.appendingPathComponent("\(UUID().uuidString)-\(safeName)")
        )
    }

    private func copyUntilFinished(_ staging: StagingPaths) async throws -> URL {
        var offset: Int64 = 0
        var identity: ChunkedSourceIdentity?
        while true {
            try throwIfCancelled()
            state = .running
            let segment = try await copySegment(to: staging.temporary, startOffset: offset, identity: identity)
            offset = segment.offset
            identity = segment.identity
            if segment.outcome == .finished {
                do {
                    try FileManager.default.moveItem(at: staging.temporary, to: staging.destination)
                } catch {
                    throw SecurityScopedFileCopier.CopyError.stagingFailed(error.localizedDescription)
                }
                return staging.destination
            }
            state = .paused
            await waitUntilResumed()
            try throwIfCancelled()
        }
    }

    private func copySegment(
        to temporary: URL,
        startOffset: Int64,
        identity: ChunkedSourceIdentity?
    ) async throws -> ChunkedCopySegmentResult {
        let request = ChunkedCopySegmentRequest(
            source: source,
            temporary: temporary,
            startOffset: startOffset,
            identity: identity,
            maximumSize: maximumSize,
            chunkSize: chunkSize,
            control: control,
            onProgress: onProgress
        )
        return try await withCheckedThrowingContinuation { continuation in
            worker.async {
                continuation.resume(with: Result { try ChunkedFileCopySegment.run(request) })
            }
        }
    }

    /// Checks the flag inside the actor, so a resume that raced the pause is never missed.
    private func waitUntilResumed() async {
        guard control.interruption == .pause else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            resumeContinuation = continuation
        }
    }

    private func throwIfCancelled() throws {
        if control.interruption == .cancel { throw CancellationError() }
    }
}
