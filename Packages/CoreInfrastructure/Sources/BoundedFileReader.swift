// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Reads a regular file while enforcing a hard upper bound on bytes returned.
public enum BoundedFileReader {
    public enum ReadError: Error, Equatable, LocalizedError, Sendable {
        case invalidSizeLimit
        case notRegularFile
        case emptyFile
        case exceedsMaximumSize

        public var errorDescription: String? {
            switch self {
            case .invalidSizeLimit:
                "The file size limit must be positive."
            case .notRegularFile:
                "The selected path is not a regular file."
            case .emptyFile:
                "The selected file is empty."
            case .exceedsMaximumSize:
                "The selected file exceeds the allowed size limit."
            }
        }
    }

    /// Reads at most `maximumSize` bytes, including when the file changes after its attributes are checked.
    public static func read(from url: URL, maximumSize: Int64) throws -> Data {
        guard maximumSize > 0, let maximumByteCount = Int(exactly: maximumSize) else {
            throw ReadError.invalidSizeLimit
        }
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard let fileType = attributes[.type] as? FileAttributeType,
              fileType == .typeRegular else {
            throw ReadError.notRegularFile
        }
        guard let fileSize = (attributes[.size] as? NSNumber)?.int64Value else {
            throw ReadError.notRegularFile
        }
        guard fileSize > 0 else { throw ReadError.emptyFile }
        guard fileSize <= maximumSize else { throw ReadError.exceedsMaximumSize }

        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        var data = Data()
        data.reserveCapacity(Int(fileSize))
        while true {
            let remaining = maximumByteCount - data.count
            let requestedCount = min(64 * 1_024, remaining == Int.max ? 64 * 1_024 : remaining + 1)
            guard let chunk = try handle.read(upToCount: requestedCount), !chunk.isEmpty else { break }
            guard chunk.count <= remaining else { throw ReadError.exceedsMaximumSize }
            data.append(chunk)
        }
        guard !data.isEmpty else { throw ReadError.emptyFile }
        return data
    }
}
