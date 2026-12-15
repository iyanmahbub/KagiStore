// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Parses a single HTTP byte range into zero-based half-open offsets.
public enum LocalHTTPByteRange {
    public enum ParseResult: Sendable, Equatable {
        case absent
        case range(Range<Int>)
        case unsatisfiable
    }

    public static func parse(_ header: String?, totalLength: Int) -> ParseResult {
        guard let header else { return .absent }
        guard totalLength > 0,
              header.lowercased().hasPrefix("bytes="),
              !header.dropFirst(6).contains(",") else { return .unsatisfiable }
        let value = header.dropFirst(6).trimmingCharacters(in: .whitespacesAndNewlines)
        let bounds = value.split(separator: "-", omittingEmptySubsequences: false)
        guard bounds.count == 2 else { return .unsatisfiable }
        if bounds[0].isEmpty {
            guard let suffixLength = Int(bounds[1]), suffixLength > 0 else { return .unsatisfiable }
            return .range((max(totalLength - suffixLength, 0))..<totalLength)
        }
        guard let lower = Int(bounds[0]), lower >= 0, lower < totalLength else { return .unsatisfiable }
        let upperInclusive: Int
        if bounds[1].isEmpty {
            upperInclusive = totalLength - 1
        } else if let requestedUpper = Int(bounds[1]), requestedUpper >= lower {
            upperInclusive = min(requestedUpper, totalLength - 1)
        } else {
            return .unsatisfiable
        }
        return .range(lower..<(upperInclusive + 1))
    }
}
