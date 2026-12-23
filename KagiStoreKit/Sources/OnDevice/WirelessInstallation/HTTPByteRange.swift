//
//  HTTPByteRange.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Resolves one HTTP byte-range request against a file size. Malformed or
/// unsupported multi-range headers are ignored as a full response; valid but
/// impossible ranges are reported as unsatisfiable.
public enum HTTPByteRange {
    public enum Resolution: Equatable, Sendable {
        case full(length: Int64)
        case partial(ClosedRange<Int64>)
        case unsatisfiable

        public var contentLength: Int64 {
            switch self {
            case .full(let length): length
            case .partial(let range): range.upperBound - range.lowerBound + 1
            case .unsatisfiable: 0
            }
        }
    }

    public static func resolve(_ header: String?, fileSize: Int64) -> Resolution {
        guard fileSize >= 0 else { return .unsatisfiable }
        guard let header else { return .full(length: fileSize) }
        let value = header.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.lowercased().hasPrefix("bytes=") else {
            return .full(length: fileSize)
        }
        let specification = value.dropFirst("bytes=".count)
        guard !specification.contains(",") else { return .full(length: fileSize) }
        let parts = specification.split(
            separator: "-", maxSplits: 1,
            omittingEmptySubsequences: false)
        guard parts.count == 2 else { return .full(length: fileSize) }
        let lower = parts[0].trimmingCharacters(in: .whitespaces)
        let upper = parts[1].trimmingCharacters(in: .whitespaces)
        guard !lower.contains(" "), !upper.contains(" ") else {
            return .full(length: fileSize)
        }

        if lower.isEmpty {
            guard let suffixLength = Int64(upper), suffixLength >= 0 else {
                return .full(length: fileSize)
            }
            guard fileSize > 0, suffixLength > 0 else { return .unsatisfiable }
            let length = min(suffixLength, fileSize)
            return .partial((fileSize - length)...(fileSize - 1))
        }

        guard let start = Int64(lower), start >= 0 else {
            return .full(length: fileSize)
        }
        guard fileSize > 0, start < fileSize else { return .unsatisfiable }
        if upper.isEmpty {
            return .partial(start...(fileSize - 1))
        }
        guard let requestedEnd = Int64(upper), requestedEnd >= 0 else {
            return .full(length: fileSize)
        }
        guard requestedEnd >= start else { return .unsatisfiable }
        return .partial(start...min(requestedEnd, fileSize - 1))
    }
}
