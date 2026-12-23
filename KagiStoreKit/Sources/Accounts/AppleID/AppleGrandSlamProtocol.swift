//
//  AppleGrandSlamProtocol.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import CryptoKit
import Foundation

/// Safe status fields extracted from an Apple GrandSlam response.
struct GrandSlamStatusDetails: Sendable, Equatable {
    let code: String?
    let message: String?
}

/// Pure request/response framing shared by native GrandSlam authentication
/// and protocol tests. This type performs no network calls and retains no
/// credentials or session tokens.
enum AppleGrandSlamResponse {
    /// GrandSlam identifiers may be represented as text or numeric property-list values.
    static func textValue(_ value: Any?) -> String? {
        if let text = value as? String {
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let number = value as? NSNumber { return number.stringValue }
        return nil
    }

    /// Binary plist fields may arrive as Data or base64 encoded JSON strings.
    static func binaryValue(_ value: Any?) -> Data? {
        if let data = value as? Data { return data }
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
            !text.isEmpty
        else { return nil }
        return Data(base64Encoded: text, options: .ignoreUnknownCharacters)
    }

    /// Extract only the small Apple session-header allowlist; never retain arbitrary response headers.
    static func sessionHeaders(from response: HTTPURLResponse) -> [String: String] {
        let rawHeaders = response.allHeaderFields.reduce(into: [String: String]()) { result, pair in
            guard let name = pair.key as? String else { return }
            result[name.lowercased()] = String(describing: pair.value)
        }
        var output: [String: String] = [:]
        if let value = rawHeaders["x-apple-id-session-id"] {
            output["X-Apple-ID-Session-Id"] = value
        }
        if let value = rawHeaders["scnt"] { output["scnt"] = value }
        if let url = response.url {
            let cookieHeaders = response.allHeaderFields.flatMap { pair -> [String] in
                guard let name = pair.key as? String,
                    name.caseInsensitiveCompare("Set-Cookie") == .orderedSame
                else {
                    return []
                }
                if let values = pair.value as? [String] { return values }
                if let value = pair.value as? String { return [value] }
                return [String(describing: pair.value)]
            }
            let cookies = cookieHeaders.flatMap { header -> [String] in
                let parsed = HTTPCookie.cookies(
                    withResponseHeaderFields: ["Set-Cookie": header], for: url)
                if !parsed.isEmpty {
                    return parsed.map { "\($0.name)=\($0.value)" }
                }
                // Some Foundation versions expose a single Set-Cookie field
                // through HTTPURLResponse in a form HTTPCookie cannot parse.
                // Preserve its cookie pair without forwarding attributes.
                guard let pair = header.split(separator: ";", maxSplits: 1).first,
                    let separator = pair.firstIndex(of: "=")
                else { return [] }
                let name = String(pair[..<separator]).trimmingCharacters(in: .whitespaces)
                let value = String(pair[pair.index(after: separator)...])
                    .trimmingCharacters(in: .whitespaces)
                let controls = CharacterSet.controlCharacters
                guard !name.isEmpty, !value.isEmpty,
                    name.rangeOfCharacter(from: controls) == nil,
                    value.rangeOfCharacter(from: controls) == nil
                else { return [] }
                return ["\(name)=\(value)"]
            }
            if !cookies.isEmpty {
                output["Cookie"] = cookies.sorted().joined(separator: "; ")
            }
        }
        return output
    }

    static func sessionHeadersOnly(from values: [String: String]) -> [String: String] {
        var result: [String: String] = [:]
        for (name, value) in values {
            switch name.lowercased() {
            case "cookie": result["Cookie"] = value
            case "scnt": result["scnt"] = value
            case "x-apple-id-session-id": result["X-Apple-ID-Session-Id"] = value
            default: continue
            }
        }
        return result
    }

    static func merging(_ current: [String: String], with updates: [String: String]) -> [String: String] {
        var result = sessionHeadersOnly(from: current)
        for (name, value) in sessionHeadersOnly(from: updates) {
            if name.caseInsensitiveCompare("Cookie") == .orderedSame {
                var cookies: [String: String] = [:]
                for pair in [result["Cookie"], value].compactMap({ $0 })
                    .flatMap({ $0.split(separator: ";") })
                {
                    let token = pair.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard let equal = token.firstIndex(of: "=") else { continue }
                    let key = String(token[..<equal]).trimmingCharacters(in: .whitespaces)
                    let cookieValue = String(token[token.index(after: equal)...])
                        .trimmingCharacters(in: .whitespaces)
                    if !key.isEmpty { cookies[key] = cookieValue }
                }
                result["Cookie"] = cookies.keys.sorted()
                    .map { "\($0)=\(cookies[$0] ?? "")" }.joined(separator: "; ")
            } else {
                result = result.filter { $0.key.caseInsensitiveCompare(name) != .orderedSame }
                result[name] = value
            }
        }
        return result
    }

    static func statusDetails(in payload: [String: Any]) -> GrandSlamStatusDetails {
        let response = payload["Response"] as? [String: Any] ?? payload
        let status =
            (response["Status"] as? [String: Any])
            ?? (response["status"] as? [String: Any])
            ?? (payload["Status"] as? [String: Any])
            ?? (payload["status"] as? [String: Any])
        let rawCode =
            status?["ec"] ?? status?["errorCode"]
            ?? response["ec"] ?? response["errorCode"]
            ?? payload["ec"] ?? payload["errorCode"]
        let code =
            (rawCode as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? (rawCode as? NSNumber)?.stringValue
        let message = [
            status?["em"], status?["error"], response["em"],
            response["Error"], response["error"], response["message"],
            payload["em"], payload["Error"], payload["error"], payload["message"],
        ]
        .compactMap { $0 as? String }
        .first
        return GrandSlamStatusDetails(code: code, message: message)
    }

    static func isNonzeroStatusCode(_ code: String?) -> Bool {
        guard let code = code?.trimmingCharacters(in: .whitespacesAndNewlines), !code.isEmpty else {
            return false
        }
        return Int(code).map { $0 != 0 } ?? (code != "0")
    }

    static func isTwoFactorChallenge(_ payload: [String: Any]) -> Bool {
        let response = payload["Response"] as? [String: Any] ?? payload
        let status =
            response["Status"] as? [String: Any]
            ?? payload["Status"] as? [String: Any]
        let authStatus = (status?["au"] as? String) ?? (response["au"] as? String)
        let code = statusDetails(in: payload).code
        let recognized = ["aklab", "trustedDeviceSecondaryAuth", "secondaryAuth"]
            .contains(authStatus ?? "")
        return code == "-20101" || (recognized && (code == nil || !isNonzeroStatusCode(code)))
    }

    /// Apple may return -22416 after code verification while the session is
    /// already authenticated. Accept only when all three session headers exist.
    static func isPostVerificationContinuation(
        _ payload: [String: Any],
        sessionHeaders: [String: String]
    ) -> Bool {
        guard statusDetails(in: payload).code == "-22416" else { return false }
        let normalized = Dictionary(
            sessionHeaders.map { ($0.key.lowercased(), $0.value) },
            uniquingKeysWith: { _, latest in latest })
        return ["x-apple-id-session-id", "scnt", "cookie"].allSatisfy {
            normalized[$0]?.isEmpty == false
        }
    }

    /// Redacts token-like values and identifiers before server text reaches UI or logs.
    static func sanitizedServerMessage(_ message: String?, limit: Int = 160) -> String? {
        guard let message else { return nil }
        let spaced = message.unicodeScalars
            .map { CharacterSet.controlCharacters.contains($0) ? " " : String($0) }
            .joined()
        let text = spaced.split(whereSeparator: \.isWhitespace).map { word -> String in
            let raw = String(word)
            let core = raw.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?()\"'"))
            let numericIdentifier = core.count >= 9 && core.allSatisfy(\.isNumber)
            guard !core.isEmpty,
                core.contains("@") || core.count >= 24 || numericIdentifier
            else { return raw }
            return raw.replacingOccurrences(of: core, with: "[redacted]")
        }.joined(separator: " ")
        let readable = text.replacingOccurrences(of: "[redacted]", with: "")
            .trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespaces))
        guard !readable.isEmpty else { return nil }
        guard text.count > limit else { return text }
        return String(text.prefix(limit)).trimmingCharacters(in: .whitespaces) + "…"
    }

    static func expectedServerProof(clientPublicKey: Data, clientProof: Data, sessionKey: Data) -> Data {
        Data(CryptoKit.SHA256.hash(data: clientPublicKey + clientProof + sessionKey))
    }

    static func serverProofMatches(
        _ proof: Data?, clientPublicKey: Data,
        clientProof: Data, sessionKey: Data
    ) -> Bool {
        guard let proof, proof.count == 32, sessionKey.count == 32 else { return false }
        return proof
            == expectedServerProof(
                clientPublicKey: clientPublicKey,
                clientProof: clientProof,
                sessionKey: sessionKey)
    }

    static func rejectionReason(code: String?, message: String?) -> String {
        let reason = safeStatusReason(for: code)
        guard let message = sanitizedServerMessage(message) else { return reason }
        return "\(reason) Apple said: \"\(message)\""
    }

    static func verificationRejectionDetails(body: Data, httpStatusCode: Int) -> String {
        let payload = (try? AnisetteGenerator.propertyList(from: body)) ?? [:]
        let serviceError = ((payload["service_errors"] ?? payload["serviceErrors"]) as? [[String: Any]])?.first
        let details = statusDetails(in: payload)
        let code = textValue(serviceError?["code"]) ?? details.code
        let message = (serviceError?["message"] as? String) ?? details.message
        var parts = ["HTTP \(httpStatusCode)"]
        if let code, !code.isEmpty { parts.append("code \(code)") }
        if let readable = sanitizedServerMessage(message) { parts.append(readable) }
        return parts.joined(separator: ": ")
    }

    static func safeStatusReason(for code: String?) -> String {
        switch code {
        case "-22406": "Apple rejected the active Apple ID credentials or session. Sign in again."
        case "-21669", "-22421": "Apple rejected the verification code. Request a new code and try again."
        case "-20101": "Apple requires additional account verification. Start a new sign-in to continue."
        case "-20209", "-20751": "Apple reports that this Apple ID is locked. Unlock it, then sign in again."
        case "-22410", "-22411", "-21668", "-20102": "Apple is limiting sign-in attempts. Wait before retrying."
        case "-45061": "The Anisette server has no provisioned machine for this device."
        case "-80045", "-80046", "-27952": "Apple rejected the Anisette machine identity."
        case "bad_request": "Apple rejected the request. Check the Anisette server and try again."
        default: "Apple rejected the GrandSlam request. Sign in again and retry."
        }
    }
}

/// Exact `init`/`complete` envelope construction from the master SRP flow.
/// Proof and public-key bytes are produced by the SRP exchange; this helper
/// only frames those values into Apple's plist request shape.
enum GrandSlamSRPFrame {
    static func initial(
        email: String, publicKey: Data,
        clientParameters: [String: Any]
    ) -> [String: Any] {
        [
            "Header": ["Version": "1.0.1"],
            "Request": [
                "A2k": publicKey, "cpd": clientParameters,
                "o": "init", "ps": ["s2k", "s2k_fo"], "u": email,
            ],
        ]
    }

    static func completion(
        email: String, proof: Data, cookie: String,
        clientParameters: [String: Any]
    ) -> [String: Any] {
        [
            "Header": ["Version": "1.0.1"],
            "Request": [
                "M1": proof, "c": cookie, "cpd": clientParameters,
                "o": "complete", "u": email,
            ],
        ]
    }
}
