//
//  LogRedactor.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Scrubs secret- and identity-shaped values from log lines before they are
/// written or exported.
///
/// Key–value forms (`password: …`, `token=…`) lose their value; the key stays
/// so the line remains useful. Free text additionally loses email addresses,
/// URLs, device identifiers, team identifiers, and long hex strings, because a
/// problem report can carry an Apple ID, a source host, a pairing identifier,
/// or a certificate serial. Public service hosts and plain diagnostics stay
/// intact so the report still explains what failed.
///
/// The pattern set is independently implemented from the privacy scrubbing in
/// Apparition's `Probe/LogScrub.swift`
/// (https://github.com/illixion/Apparition, MIT). KagiStore applies it only at
/// export boundaries; live log entries keep the narrower `StoreLog.redact`.
public struct LogRedactor: Sendable {
    public init() {}

    private static let secretPattern = try! NSRegularExpression(
        pattern: #"(?i)\b(password|passphrase|secret|token|api[_-]?key|private\s*key)\b(\s*[:=]\s*)\S+"#)
    private static let emailPattern = try! NSRegularExpression(
        pattern: "[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}")
    private static let urlPattern = try! NSRegularExpression(
        pattern: #"\b[a-z][a-z0-9+.-]*://[^\s)"']+"#, options: .caseInsensitive)
    private static let devicePattern = try! NSRegularExpression(
        pattern: #"\b(?:[0-9A-Fa-f]{8}-[0-9A-Fa-f]{16}|[0-9A-Fa-f]{40}|[0-9A-Fa-f]{8}(?:-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12})\b"#)
    private static let longHexPattern = try! NSRegularExpression(
        pattern: #"\b[0-9A-Fa-f]{16,}\b"#)
    private static let teamPattern = try! NSRegularExpression(
        pattern: #"\b(?=[A-Z0-9]*[0-9])(?=[A-Z0-9]*[A-Z])[A-Z0-9]{10}\b"#)

    public func redact(_ message: String) -> String {
        var result = message
        // Longest, most specific shapes first: a 40-hex device identifier is
        // not a "long hex" blob, and a team identifier is never hex-only.
        result = Self.replace(secretPattern, in: result, with: "$1$2<redacted>")
        result = Self.replace(emailPattern, in: result, with: "<redacted-email>")
        result = Self.replace(urlPattern, in: result, with: "<redacted-url>")
        result = Self.replace(devicePattern, in: result, with: "<redacted-device>")
        result = Self.replace(longHexPattern, in: result, with: "<redacted-hex>")
        result = Self.replace(teamPattern, in: result, with: "<redacted-team>")
        return result
    }

    private static func replace(
        _ pattern: NSRegularExpression, in text: String, with template: String
    ) -> String {
        pattern.stringByReplacingMatches(
            in: text, range: NSRange(text.startIndex..., in: text),
            withTemplate: template)
    }
}
