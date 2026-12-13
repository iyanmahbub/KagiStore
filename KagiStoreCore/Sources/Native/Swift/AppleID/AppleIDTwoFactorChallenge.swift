// Copyright (c) KagiStore. All rights reserved.

import CryptoKit
import Foundation
import KagiFoundation
import Security
import Storage

struct AppleGrandSlamResponse {
    let payload: [String: Any]
    let sessionHeaders: [String: String]
    /// Field names (never values) at the root of Apple's reply, before `Response` was unwrapped.
    let rootFields: [String]

    static func sessionHeaders(from response: HTTPURLResponse) -> [String: String] {
        let fields = response.allHeaderFields.reduce(into: [String: String]()) { result, entry in
            guard let name = entry.key as? String else { return }
            result[name.lowercased()] = String(describing: entry.value)
        }
        var headers: [String: String] = [:]
        if let value = fields["x-apple-id-session-id"] { headers["X-Apple-ID-Session-Id"] = value }
        if let value = fields["scnt"] { headers["scnt"] = value }
        if let url = response.url {
            let responseFields = response.allHeaderFields.reduce(into: [String: String]()) { result, entry in
                guard let name = entry.key as? String else { return }
                result[name] = String(describing: entry.value)
            }
            let cookies = HTTPCookie.cookies(withResponseHeaderFields: responseFields, for: url)
            if !cookies.isEmpty {
                headers["Cookie"] = cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
            }
        }
        return headers
    }

    static func isTwoFactorChallenge(_ payload: [String: Any]) -> Bool {
        let status = payload["Status"] as? [String: Any]
        let authStatus = (status?["au"] as? String) ?? (payload["au"] as? String)
        let code = statusDetails(in: payload).code
        let recognizedAuthStatus = ["aklab", "trustedDeviceSecondaryAuth", "secondaryAuth"]
            .contains(authStatus ?? "")
        let codeAllowsAuthStatus = code == nil || !isNonzeroStatusCode(code)
        return code == "-20101" || (recognizedAuthStatus && codeAllowsAuthStatus)
    }

    /// GrandSlam may return -22416 after verification while still returning the authenticated SPD.
    /// Accept that continuation only when the verification endpoint supplied a complete session.
    static func isPostVerificationContinuation(
        _ payload: [String: Any],
        sessionHeaders: [String: String]
    ) -> Bool {
        let code = statusDetails(in: payload).code
        let normalizedHeaders = Dictionary(
            sessionHeaders.map { ($0.key.lowercased(), $0.value) },
            uniquingKeysWith: { _, latest in latest }
        )
        guard code == "-22416",
              let sessionID = normalizedHeaders["x-apple-id-session-id"], !sessionID.isEmpty,
              let csrf = normalizedHeaders["scnt"], !csrf.isEmpty,
              let cookie = normalizedHeaders["cookie"], !cookie.isEmpty else { return false }
        return true
    }

    static func mergingSessionHeaders(
        _ current: [String: String],
        with updates: [String: String]
    ) -> [String: String] {
        merging(current, with: updates)
    }

    static func sessionHeadersOnly(from values: [String: String]) -> [String: String] {
        values.filter { ["cookie", "x-apple-id-session-id", "scnt"].contains($0.key.lowercased()) }
    }

    static func merging(_ current: [String: String], with updates: [String: String]) -> [String: String] {
        var result = current
        for (name, value) in updates {
            if name.caseInsensitiveCompare("Cookie") == .orderedSame {
                var cookies: [String: String] = [:]
                for pair in [result["Cookie"], value].compactMap({ $0 }).flatMap({ $0.split(separator: ";") }) {
                    let token = pair.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard let separator = token.firstIndex(of: "=") else { continue }
                    cookies[String(token[..<separator]).trimmingCharacters(in: .whitespaces)] =
                        String(token[token.index(after: separator)...]).trimmingCharacters(in: .whitespaces)
                }
                result["Cookie"] = cookies.keys.sorted().map { "\($0)=\(cookies[$0] ?? "")" }.joined(separator: "; ")
            } else {
                let key: String
                switch name.lowercased() {
                case "scnt": key = "scnt"
                case "x-apple-id-session-id": key = "X-Apple-ID-Session-Id"
                default: continue
                }
                result = result.filter { $0.key.caseInsensitiveCompare(key) != .orderedSame }
                result[key] = value
            }
        }
        return result
    }
}

private struct TwoFactorSubmission {
    let url: URL
    let sessionHeaders: [String: String]
}

private struct TwoFactorCodeSubmission {
    let code: String
    let sentViaSMS: Bool
    let adsid: String
    let identityToken: String
    let submitURL: URL
    let sessionHeaders: [String: String]
    let anisette: AnisetteHeaderBundle
}

extension AppleIDSigningService {
    // The trusted-device/SMS state machine is intentionally grouped by Apple protocol flow.
    private func prepareTwoFactorSubmission(
        sentViaSMS: Bool,
        urlBag: [String: String],
        headers: [String: String],
        sessionHeaders: [String: String]
    ) async throws -> TwoFactorSubmission {
        if sentViaSMS {
            return try await prepareSMSSession(urlBag: urlBag, headers: headers, sessionHeaders: sessionHeaders)
        }
        return try await prepareTrustedDeviceSession(urlBag: urlBag, headers: headers, sessionHeaders: sessionHeaders)
    }

    private func prepareSMSSession(
        urlBag: [String: String],
        headers: [String: String],
        sessionHeaders: [String: String]
    ) async throws -> TwoFactorSubmission {
        guard let authURL = Self.urlFromBag(["auth"], bag: urlBag),
              let phoneURL = Self.urlFromBag(["phoneNumberVerification", "verifyPhoneNumber"], bag: urlBag),
              let codeURL = Self.urlFromBag(
                  ["phoneNumberSecurityCode", "verifyPhoneNumberSecurityCode"], bag: urlBag
              ) else {
            throw KagiError.unavailable("Apple's URL bag did not provide a valid SMS verification endpoint.")
        }
        let (_, authResponse) = try await Self.httpRequest(url: authURL, method: "GET", headers: headers)
        guard (200..<300).contains(authResponse.statusCode) else {
            throw KagiError.unavailable("Apple authentication rejected the SMS verification request.")
        }
        var updatedHeaders = AppleGrandSlamResponse.merging(
            sessionHeaders,
            with: AppleGrandSlamResponse.sessionHeaders(from: authResponse)
        )
        var requestHeaders = headers
        for (name, value) in updatedHeaders { requestHeaders[name] = value }
        let body = try JSONSerialization.data(withJSONObject: ["phoneNumber": ["id": 1], "mode": "sms"])
        let (_, phoneResponse) = try await Self.httpRequest(
            url: phoneURL,
            method: "PUT",
            headers: requestHeaders,
            body: body
        )
        guard (200..<300).contains(phoneResponse.statusCode) else {
            throw KagiError.unavailable("Apple could not send the SMS verification code.")
        }
        updatedHeaders = AppleGrandSlamResponse.merging(
            updatedHeaders,
            with: AppleGrandSlamResponse.sessionHeaders(from: phoneResponse)
        )
        return TwoFactorSubmission(url: codeURL, sessionHeaders: updatedHeaders)
    }

    private func prepareTrustedDeviceSession(
        urlBag: [String: String],
        headers: [String: String],
        sessionHeaders: [String: String]
    ) async throws -> TwoFactorSubmission {
        guard let triggerURL = Self.urlFromBag(
            ["trustedDeviceSecondaryAuth"],
            bag: urlBag
        ), let validateURL = Self.urlFromBag(
            ["validateCode"],
            bag: urlBag
        ) else {
            throw KagiError.unavailable(
                "Apple's URL bag did not provide a valid trusted-device verification endpoint."
            )
        }
        let (_, response) = try await Self.httpRequest(url: triggerURL, method: "GET", headers: headers)
        guard (200..<300).contains(response.statusCode) else {
            throw KagiError.unavailable("Apple could not send a code to the trusted device.")
        }
        let updatedHeaders = AppleGrandSlamResponse.merging(
            sessionHeaders,
            with: AppleGrandSlamResponse.sessionHeaders(from: response)
        )
        return TwoFactorSubmission(url: validateURL, sessionHeaders: updatedHeaders)
    }

    private func verificationCode(
        from provider: AppleIDVerificationCodeProvider,
        sentViaSMS: Bool
    ) async throws -> String {
        guard let code = await provider(sentViaSMS)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !code.isEmpty else {
            await DiagnosticLogger.shared.record(
                domain: .certificates,
                operation: "apple-id-two-factor",
                stage: "cancelled",
                severity: .warning,
                engineUsed: "Native",
                humanSummary: "Two-factor verification was cancelled."
            )
            throw KagiError.invalidInput("Two-factor verification was cancelled.")
        }
        return code
    }

    private func submitVerificationCode(_ submission: TwoFactorCodeSubmission) async throws -> [String: String] {
        let code = submission.code
        let sessionHeaders = submission.sessionHeaders
        var headers = Self.twoFactorHeaders(
            identityToken: submission.identityToken,
            sessionHeaders: sessionHeaders,
            anisette: submission.anisette
        )
        if submission.sentViaSMS {
            headers["Content-Type"] = "application/json"
            let body = try JSONSerialization.data(
                withJSONObject: ["securityCode": ["code": code], "mode": "sms"]
            )
            let (data, response) = try await Self.httpRequest(
                url: submission.submitURL,
                method: "POST",
                headers: headers,
                body: body
            )
            guard (200..<300).contains(response.statusCode) else {
                throw KagiError.invalidInput(Self.rejectedCodeMessage(
                    "Incorrect SMS verification code.",
                    body: data,
                    statusCode: response.statusCode
                ))
            }
            return AppleGrandSlamResponse.merging(
                sessionHeaders,
                with: AppleGrandSlamResponse.sessionHeaders(from: response)
            )
        }
        headers["X-Apple-HB-Token"] = Data("\(submission.adsid):\(code)".utf8).base64EncodedString()
        headers["Security-Code"] = code
        let (data, response) = try await Self.httpRequest(url: submission.submitURL, method: "GET", headers: headers)
        guard (200..<300).contains(response.statusCode) else {
            throw KagiError.invalidInput(Self.rejectedCodeMessage(
                "Incorrect two-factor verification code.",
                body: data,
                statusCode: response.statusCode
            ))
        }
        return AppleGrandSlamResponse.merging(
            sessionHeaders,
            with: AppleGrandSlamResponse.sessionHeaders(from: response)
        )
    }

    static func rejectedCodeMessage(_ summary: String, body: Data, statusCode: Int) -> String {
        let details = AppleGrandSlamResponse.verificationRejectionDetails(body: body, httpStatusCode: statusCode)
        return "\(summary) (\(details))"
    }

    private static func twoFactorHeaders(
        identityToken: String,
        sessionHeaders: [String: String],
        anisette: AnisetteHeaderBundle
    ) -> [String: String] {
        var headers = anisette.headers
        headers["User-Agent"] = anisette.userAgent
        headers["X-MMe-Client-Info"] = anisette.clientInfo
        headers["X-Apple-Identity-Token"] = identityToken
        headers["Accept"] = "application/json"
        for (name, value) in sessionHeaders { headers[name] = value }
        return headers
    }

    private func recordChallengeStatus(_ stage: String, sentViaSMS: Bool) async {
        let summary = stage == "verified"
            ? "Two-factor verification succeeded."
            : "Two-factor verification was requested."
        await DiagnosticLogger.shared.record(
            domain: .certificates,
            operation: "apple-id-two-factor",
            stage: stage,
            severity: .info,
            engineUsed: "Native",
            humanSummary: summary,
            state: ["deliveryMethod": sentViaSMS ? "sms" : "trusted-device"]
        )
    }

    // Apple challenge completion needs the session, endpoint bag, delivery mode, and callback.
    // swiftlint:disable:next function_parameter_count
    func completeTwoFactorChallenge(
        adsid: String,
        idmsToken: String,
        sentViaSMS: Bool,
        urlBag: [String: String],
        anisette: AnisetteHeaderBundle,
        sessionHeaders: [String: String] = [:],
        codeProvider: AppleIDVerificationCodeProvider
    ) async throws -> [String: String] {
        await recordChallengeStatus("started", sentViaSMS: sentViaSMS)
        let identityToken = Data("\(adsid):\(idmsToken)".utf8).base64EncodedString()
        var headers = anisette.headers
        for (name, value) in sessionHeaders { headers[name] = value }
        headers["User-Agent"] = anisette.userAgent
        headers["X-MMe-Client-Info"] = anisette.clientInfo
        headers["X-Apple-Identity-Token"] = identityToken
        headers["Accept"] = "application/json"
        let submission = try await prepareTwoFactorSubmission(
            sentViaSMS: sentViaSMS,
            urlBag: urlBag,
            headers: headers,
            sessionHeaders: sessionHeaders
        )
        var currentSessionHeaders = submission.sessionHeaders
        let submitURL = submission.url

        let rawCode = try await verificationCode(from: codeProvider, sentViaSMS: sentViaSMS)

        let codeSubmission = TwoFactorCodeSubmission(
            code: rawCode,
            sentViaSMS: sentViaSMS,
            adsid: adsid,
            identityToken: identityToken,
            submitURL: submitURL,
            sessionHeaders: currentSessionHeaders,
            anisette: anisette
        )
        currentSessionHeaders = try await submitVerificationCode(codeSubmission)
        await recordChallengeStatus("verified", sentViaSMS: sentViaSMS)
        return currentSessionHeaders
    }
}

extension AppleIDSigningService {
    private static func urlFromBag(_ keys: [String], bag: [String: String]) -> URL? {
        for key in keys {
            guard let rawURL = bag[key],
                  let url = secureHTTPSURL(rawURL) else {
                continue
            }
            return url
        }
        return nil
    }

    static func secureHTTPSURL(_ rawURL: String) -> URL? {
        guard let url = URL(string: rawURL),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https",
              let host = components.host?.lowercased(),
              host == "apple.com" || host.hasSuffix(".apple.com"),
              components.port == nil || components.port == 443,
              components.user == nil,
              components.password == nil else {
            return nil
        }
        return url
    }

    func sendGrandSlamRequest(
        url: URL,
        payload: [String: Any],
        anisette: AnisetteHeaderBundle,
        sessionHeaders: [String: String] = [:]
    ) async throws -> AppleGrandSlamResponse {
        let body = try PropertyListSerialization.data(fromPropertyList: payload, format: .xml, options: 0)
        let headers = GrandSlamAppTokenExchange.requestHeaders(anisette: anisette, sessionHeaders: sessionHeaders)
        let (data, response) = try await Self.httpRequest(url: url, method: "POST", headers: headers, body: body)
        let request = payload["Request"] as? [String: Any]
        let rawOperation = request?["o"] as? String
        let operation = rawOperation.flatMap { ["init", "complete", "apptokens"].contains($0) ? $0 : nil }
            ?? "unknown"

        guard (200..<300).contains(response.statusCode) else {
            let errorPayload = (try? Self.parseApplePlistOrJSON(data)) ?? [:]
            try await validateGrandSlamResponse(
                errorPayload,
                requestOperation: operation,
                httpStatusCode: response.statusCode,
                sessionHeaders: sessionHeaders
            )
            throw AppleIDAuthenticationError(
                httpStatusCode: response.statusCode,
                grandSlamCode: nil,
                reason: "Apple's GrandSlam endpoint rejected the request."
            )
        }

        let parsed = try Self.parseApplePlistOrJSON(data)
        let responsePayload = (parsed["Response"] as? [String: Any]) ?? parsed
        try await validateGrandSlamResponse(
            responsePayload,
            requestOperation: operation,
            sessionHeaders: sessionHeaders
        )
        return AppleGrandSlamResponse(
            payload: responsePayload,
            sessionHeaders: AppleGrandSlamResponse.sessionHeaders(from: response),
            rootFields: GrandSlamResponseSummary.fieldNames(in: parsed)
        )
    }
}
