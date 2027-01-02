//
//  LogRedactor.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Scrubs secret-shaped values from log lines before they are
/// written. Key–value forms (`password: …`, `token=…`) lose their
/// value; the key stays so the line remains useful.
public struct LogRedactor: Sendable {
    public init() {}

    private static let pattern = try! NSRegularExpression(
        pattern: #"(?i)\b(password|passphrase|secret|token|api[_-]?key|private(?:\s*|[_-])key)\b(\s*[:=]\s*)\S+"#)

    public func redact(_ message: String) -> String {
        let range = NSRange(message.startIndex..., in: message)
        return Self.pattern.stringByReplacingMatches(
            in: message, range: range,
            withTemplate: "$1$2<redacted>")
    }
}
