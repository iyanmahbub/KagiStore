//
//  BatchSigningStager.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Darwin
import Foundation

/// Cancellable, no-follow chunked copies for package and injection staging.
/// The destination is exclusive and is removed on cancellation or write failure.
enum BatchSigningStager {
    static func copyFile(
        from source: URL, to destination: URL,
        onChunk: @Sendable (Int64) -> Void = { _ in }
    ) async throws {
        try Task.checkCancellation()
        let sourceDescriptor = source.path.withCString {
            Darwin.open($0, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard sourceDescriptor >= 0 else { throw posixFailure() }
        var sourceStatus = stat()
        guard Darwin.fstat(sourceDescriptor, &sourceStatus) == 0 else {
            let error = errno
            Darwin.close(sourceDescriptor)
            throw POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO)
        }
        guard (sourceStatus.st_mode & S_IFMT) == S_IFREG else {
            Darwin.close(sourceDescriptor)
            throw POSIXError(.EINVAL)
        }
        let reader = FileHandle(fileDescriptor: sourceDescriptor, closeOnDealloc: true)
        defer { try? reader.close() }

        let destinationDescriptor = destination.path.withCString {
            Darwin.open($0, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
        }
        guard destinationDescriptor >= 0 else { throw posixFailure() }
        var completed = false
        defer {
            if !completed { try? FileManager.default.removeItem(at: destination) }
        }
        let writer = FileHandle(fileDescriptor: destinationDescriptor, closeOnDealloc: true)
        defer { try? writer.close() }

        var bytesCopied: Int64 = 0
        while true {
            try Task.checkCancellation()
            guard let chunk = try reader.read(upToCount: 1_048_576), !chunk.isEmpty else { break }
            try writer.write(contentsOf: chunk)
            bytesCopied += Int64(chunk.count)
            onChunk(bytesCopied)
        }
        try Task.checkCancellation()
        try writer.synchronize()
        completed = true
    }

    private static func posixFailure() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}
