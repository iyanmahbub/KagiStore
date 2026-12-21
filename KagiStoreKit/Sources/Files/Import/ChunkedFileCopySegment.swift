//
//  ChunkedFileCopySegment.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Thread-safe pause and cancel flags shared between an import session and its copy worker.
///
/// The `NSLock` protects every read and write, which keeps the class safely `@unchecked Sendable`.
final class ChunkedImportControl: @unchecked Sendable {
    enum Interruption: Equatable {
        case none
        case pause
        case cancel
    }

    private let lock = NSLock()
    private var pauseRequested = false
    private var cancelRequested = false

    /// Cancellation wins over a pending pause.
    var interruption: Interruption {
        lock.lock()
        defer { lock.unlock() }
        if cancelRequested { return .cancel }
        return pauseRequested ? .pause : .none
    }

    func requestPause() {
        lock.lock()
        pauseRequested = true
        lock.unlock()
    }

    func clearPause() {
        lock.lock()
        pauseRequested = false
        lock.unlock()
    }

    func requestCancel() {
        lock.lock()
        cancelRequested = true
        lock.unlock()
    }
}

/// Size and modification time that must still match before a partial copy may continue.
struct ChunkedSourceIdentity: Equatable, Sendable {
    let size: Int64
    let modified: Date?
}

struct ChunkedCopySegmentRequest: Sendable {
    let source: URL
    let temporary: URL
    let startOffset: Int64
    let identity: ChunkedSourceIdentity?
    let maximumSize: Int64?
    let chunkSize: Int
    let control: ChunkedImportControl
    let onProgress: (@Sendable (FileImportProgress) -> Void)?
}

struct ChunkedCopySegmentResult: Sendable {
    enum Outcome: Sendable {
        case finished
        case paused
    }

    let outcome: Outcome
    let offset: Int64
    let identity: ChunkedSourceIdentity
}

/// Copies one uninterrupted stretch of a source file under file coordination.
///
/// A segment ends when the file is complete or when a pause is requested at a chunk boundary.
/// Nothing stays open or coordinated between segments, so a long pause never blocks a file provider.
enum ChunkedFileCopySegment {
    typealias CopyError = SecurityScopedFileCopier.CopyError

    static func run(_ request: ChunkedCopySegmentRequest) throws -> ChunkedCopySegmentResult {
        var coordinationError: NSError?
        var outcome: Result<ChunkedCopySegmentResult, any Error>?
        NSFileCoordinator(filePresenter: nil).coordinate(
            readingItemAt: request.source,
            options: [],
            error: &coordinationError
        ) { readableURL in
            outcome = Result<ChunkedCopySegmentResult, any Error> {
                try copy(from: readableURL, request: request)
            }
        }
        if let coordinationError {
            throw CopyError.coordinationFailed(SecurityScopedFileCopier.errorDetail(coordinationError))
        }
        guard let outcome else {
            throw CopyError.coordinationFailed("The file coordinator did not invoke its read operation.")
        }
        return try outcome.get()
    }

    private static func copy(
        from readableURL: URL,
        request: ChunkedCopySegmentRequest
    ) throws -> ChunkedCopySegmentResult {
        let identity = try inspect(readableURL, maximumSize: request.maximumSize)
        let offset = resumeOffset(for: request, identity: identity)
        let (input, output) = try openHandles(source: readableURL, request: request, offset: offset)
        defer {
            try? input.close()
            try? output.close()
        }
        request.onProgress?(FileImportProgress(bytesCopied: offset, totalBytes: identity.size))
        let result = try copyChunks(from: input, to: output, offset: offset, identity: identity, request: request)
        if result.outcome == .finished {
            guard try inspect(readableURL, maximumSize: request.maximumSize) == identity else {
                throw CopyError.stagingFailed("The source file changed while it was being imported.")
            }
        }
        return result
    }

    private static func copyChunks(
        from input: FileHandle,
        to output: FileHandle,
        offset startOffset: Int64,
        identity: ChunkedSourceIdentity,
        request: ChunkedCopySegmentRequest
    ) throws -> ChunkedCopySegmentResult {
        var offset = startOffset
        while offset < identity.size {
            switch request.control.interruption {
            case .cancel:
                throw CancellationError()
            case .pause:
                return ChunkedCopySegmentResult(outcome: .paused, offset: offset, identity: identity)
            case .none:
                break
            }
            let copied = try copyChunk(from: input, to: output, size: request.chunkSize)
            guard copied > 0 else { break }
            offset += Int64(copied)
            request.onProgress?(FileImportProgress(bytesCopied: offset, totalBytes: identity.size))
        }
        guard offset == identity.size else {
            throw CopyError.stagingFailed("The source file changed while it was being imported.")
        }
        return ChunkedCopySegmentResult(outcome: .finished, offset: offset, identity: identity)
    }

    /// An autorelease pool per chunk keeps memory flat while a multi-gigabyte archive streams through.
    private static func copyChunk(from input: FileHandle, to output: FileHandle, size: Int) throws -> Int {
        try autoreleasepool { () throws -> Int in
            guard let chunk = try input.read(upToCount: size), !chunk.isEmpty else { return 0 }
            try output.write(contentsOf: chunk)
            return chunk.count
        }
    }

    /// Returns a URL for the same path with no cached resource values.
    ///
    /// A URL object caches the values it has read, and every segment reuses the same URLs. A cached size
    /// would hide a source that was replaced while the import was paused, so the copy would resume at a
    /// stale offset instead of starting over.
    private static func uncached(_ url: URL) -> URL {
        URL(fileURLWithPath: url.path)
    }

    private static func inspect(_ url: URL, maximumSize: Int64?) throws -> ChunkedSourceIdentity {
        let values = try uncached(url).resourceValues(forKeys: [
            .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey,
        ])
        guard values.isSymbolicLink != true, values.isRegularFile == true else {
            throw CopyError.notRegularFile
        }
        let size = Int64(values.fileSize ?? 0)
        if let maximumSize, size > maximumSize { throw CopyError.exceedsMaximumSize }
        return ChunkedSourceIdentity(size: size, modified: values.contentModificationDate)
    }

    /// Continues from the saved offset only when the source is unchanged and the partial file is intact.
    private static func resumeOffset(
        for request: ChunkedCopySegmentRequest,
        identity: ChunkedSourceIdentity
    ) -> Int64 {
        let partialValues = try? uncached(request.temporary).resourceValues(forKeys: [.fileSizeKey])
        let partialSize = Int64(partialValues?.fileSize ?? 0)
        guard request.startOffset > 0,
            request.identity == identity,
            request.startOffset <= identity.size,
            partialSize >= request.startOffset
        else { return 0 }
        return request.startOffset
    }

    private static func openHandles(
        source: URL,
        request: ChunkedCopySegmentRequest,
        offset: Int64
    ) throws -> (input: FileHandle, output: FileHandle) {
        let fileManager = FileManager.default
        guard
            fileManager.fileExists(atPath: request.temporary.path)
                || fileManager.createFile(atPath: request.temporary.path, contents: nil)
        else {
            throw CopyError.stagingFailed("The staging file could not be created.")
        }
        let input = try FileHandle(forReadingFrom: source)
        let output = try FileHandle(forWritingTo: request.temporary)
        let position = UInt64(clamping: offset)
        try output.truncate(atOffset: position)
        try output.seek(toOffset: position)
        try input.seek(toOffset: position)
        return (input, output)
    }
}
