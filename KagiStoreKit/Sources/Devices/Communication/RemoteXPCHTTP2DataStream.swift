//
//  RemoteXPCHTTP2DataStream.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Bounded response-body collector for one HTTP/2 stream.
/// HTTP/2 DATA frame padding must be removed by the frame layer before bytes
/// are appended here. This collector does not implement file-transfer streams.
public struct RemoteXPCHTTP2DataStream: Sendable, Equatable {
    public enum StreamError: Error, Equatable, Sendable {
        case alreadyFinished
        case bodyTooLarge
        case contentLengthExceeded
        case contentLengthMismatch(expected: UInt64, actual: UInt64)
        case emptyChunk
    }

    public let maximumBodyByteCount: Int
    public let expectedContentLength: UInt64?
    public private(set) var body = Data()
    public private(set) var isFinished = false

    public init(
        expectedContentLength: UInt64? = nil,
        maximumBodyByteCount: Int = RemoteXPCMessageCodec.maximumBodyByteCount
    ) {
        self.expectedContentLength = expectedContentLength
        self.maximumBodyByteCount = max(0, maximumBodyByteCount)
    }

    /// Appends one unpadded DATA payload. END_STREAM validates the declared
    /// content length before the body is made available to the caller.
    public mutating func append(_ chunk: Data, endStream: Bool) throws {
        guard !isFinished else { throw StreamError.alreadyFinished }
        guard !chunk.isEmpty || endStream else { throw StreamError.emptyChunk }
        guard chunk.count <= maximumBodyByteCount - body.count else {
            throw StreamError.bodyTooLarge
        }
        let newCount = UInt64(body.count) + UInt64(chunk.count)
        if let expectedContentLength, newCount > expectedContentLength {
            throw StreamError.contentLengthExceeded
        }
        body.append(chunk)
        if endStream {
            if let expectedContentLength, newCount != expectedContentLength {
                throw StreamError.contentLengthMismatch(
                    expected: expectedContentLength, actual: newCount)
            }
            isFinished = true
        }
    }

    /// Returns the body only after END_STREAM and length validation.
    public func completedBody() throws -> Data {
        guard isFinished else { throw StreamError.alreadyFinished }
        return body
    }
}
