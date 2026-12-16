// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// A portable settings difference with its value rendered for a deterministic text payload.
public struct PortableSettingDifference: Equatable, Sendable {
    public let key: String
    public let value: String

    public init(key: String, value: String) {
        self.key = key
        self.value = value
    }
}

/// Computes a stable diff from explicitly persisted values and registered defaults.
public enum PortableSettingsDiff {
    public static func differences(
        persisted: [String: String],
        registeredDefaults: [String: String]
    ) -> [PortableSettingDifference] {
        persisted.keys.sorted().compactMap { key -> PortableSettingDifference? in
            guard let value = persisted[key],
                  let defaultValue = registeredDefaults[key],
                  value != defaultValue else { return nil }
            return PortableSettingDifference(key: key, value: value)
        }
    }
}

/// The sanitized payload and exact count of sensitive values replaced in that payload.
public struct PortableRedactionResult: Equatable, Sendable {
    public let text: String
    public let maskedValueCount: Int

    public init(text: String, maskedValueCount: Int) {
        self.text = text
        self.maskedValueCount = maskedValueCount
    }
}

/// Redacts emails, certificate serials, developer team IDs, and device UDIDs for portable exports.
public enum PortableExportRedactor {
    private static let patterns: [(pattern: String, replacement: String)] = [
        (
            #"(?i)\b[A-Z0-9_.-]*(?:device[_ -]?udid|udid)"#
                + #"\s*[:=#]\s*["']?[A-F0-9]{40}["']?(?=[^A-Z0-9]|$)"#,
            "udid=[REDACTED UDID]"
        ),
        (
            #"(?i)\b[A-Z0-9_.-]*(?:certificate[_ -]*)?serial(?:[_ -]*(?:number|no))?"#
                + #"\s*[:=#]\s*["']?[A-F0-9:-]{8,}["']?(?=[^A-Z0-9]|$)"#,
            "serial=[REDACTED CERTIFICATE SERIAL]"
        ),
        (
            #"(?i)\b[A-Z0-9_.-]*team(?:[_ -]?(?:identifier|id))"#
                + #"\s*[:=#]\s*["']?[A-Z0-9]{10}["']?(?=[^A-Z0-9]|$)"#,
            "team=[REDACTED TEAM ID]"
        ),
        (#"(?i)\b[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}\b"#, "[REDACTED EMAIL]")
    ]

    public static func redact(_ value: String) -> PortableRedactionResult {
        var output = value
        var count = 0
        for item in patterns {
            guard let expression = try? NSRegularExpression(pattern: item.pattern) else { continue }
            let range = NSRange(output.startIndex..<output.endIndex, in: output)
            let matches = expression.matches(in: output, range: range)
            guard !matches.isEmpty else { continue }
            count += matches.count
            output = expression.stringByReplacingMatches(
                in: output,
                range: range,
                withTemplate: item.replacement
            )
        }
        return PortableRedactionResult(text: output, maskedValueCount: count)
    }
}
