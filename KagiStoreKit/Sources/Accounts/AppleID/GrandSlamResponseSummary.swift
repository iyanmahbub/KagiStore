//
//  GrandSlamResponseSummary.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import Foundation

/// What a GrandSlam response says about itself, reduced to facts that are safe to log and to show:
/// Apple's own `ec` and sanitized `em`, plus the names (never the values) of the fields it carries.
struct GrandSlamResponseSummary: Equatable, Sendable {
    static let fieldLimit = 24

    /// Apple's exact `ec` value; `nil` when the response carries no status code.
    let code: String?
    /// Apple's `em` text with tokens, long identifiers and e-mail addresses redacted.
    let message: String?
    /// Sorted field names of the response payload.
    let fields: [String]
    /// Sorted field names of a nested `Response` dictionary; empty when there is none.
    let nestedFields: [String]

    /// - Parameters:
    ///   - payload: The status-bearing dictionary: Apple's `Response` dictionary, or the root when
    ///     the reply has none.
    ///   - rootFields: The field names of the reply's root, when the caller already unwrapped it.
    init(payload: [String: Any], rootFields: [String]? = nil) {
        let details = AppleGrandSlamResponse.statusDetails(in: payload)
        code = details.code
        message = AppleGrandSlamResponse.sanitizedServerMessage(details.message)
        if let rootFields {
            fields = rootFields
            nestedFields = rootFields.contains("Response") ? GrandSlamResponseSummary.fieldNames(in: payload) : []
        } else {
            fields = GrandSlamResponseSummary.fieldNames(in: payload)
            var nested: [String] = []
            if let response = payload["Response"] as? [String: Any] {
                nested = GrandSlamResponseSummary.fieldNames(in: response)
            }
            nestedFields = nested
        }
    }

    /// Sorted field names with anything that looks like a secret replaced. Values are never read.
    static func fieldNames(in dictionary: [String: Any]) -> [String] {
        dictionary.keys.sorted().prefix(fieldLimit).map { name in
            AppleGrandSlamResponse.sanitizedServerMessage(name, limit: 48) ?? "[redacted]"
        }
    }

    static func list(_ names: [String]) -> String {
        names.isEmpty ? "none" : names.joined(separator: ", ")
    }

    /// Names the kind of value a field holds, without describing the value itself.
    static func kind(of value: Any?) -> String {
        guard let value else { return "absent" }
        switch value {
        case is Data: return "data"
        case is String: return "text"
        case is NSNumber: return "a number"
        case is [Any]: return "a list"
        case is [String: Any]: return "a dictionary"
        default: return "an unsupported type"
        }
    }

    /// `Apple code <ec>: <em or reason>`, the form appended to every surfaced token error. Apple's
    /// `em` leads when the code reports a failure; with a zero or missing code the `em` is only
    /// informational, so the real reason is kept next to it.
    func appleStatus(reason: String) -> String {
        let label = "Apple code \(code ?? "none")"
        guard let message else { return "\(label): \(reason)" }
        guard !AppleGrandSlamResponse.isNonzeroStatusCode(code) else { return "\(label): \(message)" }
        return "\(label): \(message); \(reason)"
    }

    /// One trace sentence. The live console shows only the summary text, so it carries these facts.
    var traceDescription: String {
        var text = "Apple ec \(code ?? "none"), em \(message ?? "none"); fields: \(Self.list(fields))"
        if !nestedFields.isEmpty {
            text += "; Response fields: \(Self.list(nestedFields))"
        }
        return text
    }
}
