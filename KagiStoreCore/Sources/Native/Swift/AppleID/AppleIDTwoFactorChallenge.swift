// Copyright (c) KagiStore. All rights reserved.

import CryptoKit
import Foundation
import KagiFoundation
import Security
import Storage

struct AppleGrandSlamResponse {
    let payload: [String: Any]
    let sessionHeaders: [String: String]

    static func sessionHeaders(from response: HTTPURLResponse) -> [String: String] {
        let responseFields = response.allHeaderFields.reduce(into: [String: String]()) { result, entry in
            guard let name = entry.key as? String else { return }
            result[name] = String(describing: entry.value)
        }
        let fields = responseFields.reduce(into: [String: String]()) { result, entry in
            result[entry.key.lowercased()] = entry.value
        }
        var headers: [String: String] = [:]
        if let value = fields["x-apple-id-session-id"] { headers["X-Apple-ID-Session-Id"] = value }
        if let value = fields["scnt"] { headers["scnt"] = value }
        if let url = response.url {
            let cookies = HTTPCookie.cookies(withResponseHeaderFields: responseFields, for: url)
            if !cookies.isEmpty {
                headers["Cookie"] = cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
            }
        }
        return headers
    }

    static func mergingSessionHeaders(
        _ existing: [String: String],
        with updates: [String: String]
    ) -> [String: String] {
        var merged = existing
        for (name, value) in updates {
            if name.caseInsensitiveCompare("Cookie") == .orderedSame {
                let existingCookie = merged.first { $0.key.caseInsensitiveCompare("Cookie") == .orderedSame }?.value
                merged["Cookie"] = mergedCookies(existingCookie, value)
                continue
            }
            merged = merged.filter { $0.key.caseInsensitiveCompare(name) != .orderedSame }
            let canonicalName = switch name.lowercased() {
            case "x-apple-id-session-id": "X-Apple-ID-Session-Id"
            case "scnt": "scnt"
            default: name
            }
            merged[canonicalName] = value
        }
        return merged
    }

    static func sessionHeadersOnly(from headers: [String: String]) -> [String: String] {
        let allowed = Set(["x-apple-id-session-id", "scnt", "cookie"])
        return headers.filter { allowed.contains($0.key.lowercased()) }
    }

    private static func mergedCookies(_ existing: String?, _ updates: String) -> String {
        var cookies: [String: String] = [:]
        for field in [existing, Optional(updates)].compactMap({ $0 }) {
            for item in field.split(separator: ";") {
                let pair = item.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let separator = pair.firstIndex(of: "=") else { continue }
                let name = String(pair[..<separator]).trimmingCharacters(in: .whitespacesAndNewlines)
                let value = String(pair[pair.index(after: separator)...])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { continue }
                cookies[name] = value
            }
        }
        return cookies.keys.sorted().map { "\($0)=\(cookies[$0] ?? "")" }.joined(separator: "; ")
    }
}

extension AppleIDSigningService {
    // The trusted-device/SMS state machine is intentionally grouped by Apple protocol flow.
    // swiftlint:disable function_body_length cyclomatic_complexity
    // Apple challenge completion needs the session, endpoint bag, delivery mode, and callback.
    // swiftlint:disable:next function_parameter_count
    func completeTwoFactorChallenge(
        adsid: String,
        idmsToken: String,
        sentViaSMS: Bool,
        urlBag: [String: String],
        anisette: AnisetteHeaderBundle,
        sessionHeaders: [String: String],
        refreshAnisette: AppleIDAnisetteRefreshProvider,
        codeProvider: AppleIDVerificationCodeProvider
    ) async throws -> [String: String] {
        await DiagnosticLogger.shared.record(
            domain: .certificates,
            operation: "apple-id-two-factor",
            stage: "prompt-requested",
            severity: .info,
            engineUsed: "Native",
            humanSummary: "Two-factor verification was requested.",
            state: ["deliveryMethod": sentViaSMS ? "sms" : "trusted-device"]
        )
        let identityToken = Data("\(adsid):\(idmsToken)".utf8).base64EncodedString()
        var headers = anisette.headers
        headers["User-Agent"] = anisette.userAgent
        headers["X-MMe-Client-Info"] = anisette.clientInfo
        headers["X-Apple-Identity-Token"] = identityToken
        headers["Accept"] = "application/x-plist"
        headers["Accept-Language"] = "en-us"
        headers["Content-Type"] = "application/x-plist"
        for (name, value) in sessionHeaders { headers[name] = value }

        let triggerURL = Self.urlFromBag(
            ["trustedDeviceSecondaryAuth"],
            bag: urlBag,
            fallback: "https://gsa.apple.com/auth/verify/trusteddevice"
        )
        let validateURL = Self.urlFromBag(
            ["validateCode"],
            bag: urlBag,
            fallback: "https://gsa.apple.com/grandslam/GsService2/validate"
        )
        let authURL = Self.urlFromBag(["auth"], bag: urlBag, fallback: "https://gsa.apple.com/auth")
        let phoneURL = Self.urlFromBag(
            ["phoneNumberVerification", "verifyPhoneNumber"],
            bag: urlBag,
            fallback: "https://gsa.apple.com/auth/verify/phone"
        )
        let smsCodeURL = Self.urlFromBag(
            ["phoneNumberSecurityCode", "verifyPhoneNumberSecurityCode"],
            bag: urlBag,
            fallback: "https://gsa.apple.com/auth/verify/phone/securitycode"
        )
        guard let triggerURL, let validateURL, let authURL, let phoneURL, let smsCodeURL else {
            throw KagiError.unavailable("Apple's URL bag did not provide valid two-factor endpoints.")
        }

        var useSMS = sentViaSMS
        if useSMS {
            let freshAnisette = try await refreshAnisette()
            replaceAnisetteHeaders(with: freshAnisette, in: &headers)
            try await requestSMSCode(authURL: authURL, phoneURL: phoneURL, headers: &headers)
        } else {
            let (_, response) = try await Self.httpRequest(url: triggerURL, method: "GET", headers: headers)
            guard (200..<300).contains(response.statusCode) else {
                throw KagiError.unavailable(
                    "Apple could not send a trusted-device code (HTTP \(response.statusCode))."
                )
            }
            mergeTwoFactorSessionHeaders(from: response, into: &headers)
        }

        var previousError: String?
        while true {
            switch await codeProvider(useSMS, previousError) {
            case .sendSMS:
                let freshAnisette = try await refreshAnisette()
                replaceAnisetteHeaders(with: freshAnisette, in: &headers)
                try await requestSMSCode(authURL: authURL, phoneURL: phoneURL, headers: &headers)
                useSMS = true
                previousError = nil
            case .cancel:
                await DiagnosticLogger.shared.record(
                    domain: .certificates,
                    operation: "apple-id-two-factor",
                    stage: "cancelled",
                    severity: .warning,
                    engineUsed: "Native",
                    humanSummary: "Two-factor verification was cancelled."
                )
                throw KagiError.invalidInput("Two-factor verification was cancelled.")
            case .verifyCode(let rawCode):
                let code = String(rawCode.filter { $0.isASCII && $0.isNumber }.prefix(6))
                guard code.count == 6 else {
                    throw KagiError.invalidInput("Enter the six-digit Apple verification code.")
                }
                let freshAnisette = try await refreshAnisette()
                replaceAnisetteHeaders(with: freshAnisette, in: &headers)
                let result: (Data, HTTPURLResponse)
                if useSMS {
                    headers["Content-Type"] = "application/json"
                    let body = try JSONSerialization.data(withJSONObject: [
                        "phoneNumber": ["id": 1],
                        "securityCode": ["code": code],
                        "mode": "sms"
                    ])
                    result = try await Self.httpRequest(
                        url: smsCodeURL,
                        method: "POST",
                        headers: headers,
                        body: body
                    )
                } else {
                    headers["Content-Type"] = "application/x-plist"
                    headers["security-code"] = code
                    result = try await Self.httpRequest(
                        url: validateURL,
                        method: "GET",
                        headers: headers
                    )
                    headers.removeValue(forKey: "security-code")
                }
                do {
                    try validateTwoFactorResponse(
                        result.0,
                        response: result.1,
                        fallback: "Apple rejected the two-factor verification code."
                    )
                } catch let error as AppleIDAuthenticationError where error.kind == .invalidVerificationCode {
                    previousError = error.localizedDescription
                    continue
                }
                mergeTwoFactorSessionHeaders(from: result.1, into: &headers)
                await DiagnosticLogger.shared.record(
                    domain: .certificates,
                    operation: "apple-id-two-factor",
                    stage: "verified",
                    severity: .info,
                    engineUsed: "Native",
                    humanSummary: "Two-factor verification succeeded.",
                    state: ["deliveryMethod": useSMS ? "sms" : "trusted-device"]
                )
                return AppleGrandSlamResponse.sessionHeadersOnly(from: headers)
            }
        }
    }

    private func replaceAnisetteHeaders(
        with bundle: AnisetteHeaderBundle,
        in headers: inout [String: String]
    ) {
        let machineHeaderNames = Set(bundle.headers.keys.map { $0.lowercased() })
        let preservedHeaders = headers.filter { key, _ in
            let lowercasedKey = key.lowercased()
            return !machineHeaderNames.contains(lowercasedKey)
                && lowercasedKey != "user-agent"
                && lowercasedKey != "x-mme-client-info"
        }
        headers = bundle.headers
        headers["User-Agent"] = bundle.userAgent
        headers["X-MMe-Client-Info"] = bundle.clientInfo
        for (name, value) in preservedHeaders { headers[name] = value }
        headers["Accept"] = "application/x-plist"
        headers["Content-Type"] = "application/x-plist"
    }

    private func requestSMSCode(
        authURL: URL,
        phoneURL: URL,
        headers: inout [String: String]
    ) async throws {
        var smsHeaders = headers
        smsHeaders["Accept"] = "application/json"
        smsHeaders["Content-Type"] = "application/json"
        let (_, authResponse) = try await Self.httpRequest(url: authURL, method: "GET", headers: smsHeaders)
        guard (200..<300).contains(authResponse.statusCode) else {
            throw KagiError.unavailable(
                "Apple rejected the SMS session (HTTP \(authResponse.statusCode))."
            )
        }
        mergeTwoFactorSessionHeaders(from: authResponse, into: &headers)
        smsHeaders = headers
        smsHeaders["Accept"] = "application/json"
        smsHeaders["Content-Type"] = "application/json"
        let body = try JSONSerialization.data(withJSONObject: ["phoneNumber": ["id": 1], "mode": "sms"])
        let (data, response) = try await Self.httpRequest(
            url: phoneURL,
            method: "PUT",
            headers: smsHeaders,
            body: body
        )
        try validateTwoFactorResponse(
            data,
            response: response,
            fallback: "Apple could not send the SMS verification code."
        )
        mergeTwoFactorSessionHeaders(from: response, into: &headers)
    }

    private func validateTwoFactorResponse(
        _ data: Data,
        response: HTTPURLResponse,
        fallback: String
    ) throws {
        let parsed = (try? Self.parseApplePlistOrJSON(data)) ?? [:]
        let status = parsed["Status"] as? [String: Any]
        let code: String? = {
            if let value = status?["ec"] as? String { return value }
            if let value = status?["ec"] as? NSNumber { return value.stringValue }
            if let value = parsed["ec"] as? String { return value }
            if let value = parsed["ec"] as? NSNumber { return value.stringValue }
            return nil
        }()
        let message = (status?["em"] as? String) ?? (parsed["em"] as? String)
        if let code, code != "0" {
            throw AppleIDAuthenticationError(
                httpStatusCode: response.statusCode,
                grandSlamCode: code,
                reason: message ?? fallback
            )
        }
        guard (200..<300).contains(response.statusCode) else {
            throw AppleIDAuthenticationError(
                httpStatusCode: response.statusCode,
                grandSlamCode: code,
                reason: message ?? fallback
            )
        }
    }

    private func mergeTwoFactorSessionHeaders(from response: HTTPURLResponse, into headers: inout [String: String]) {
        headers = AppleGrandSlamResponse.mergingSessionHeaders(
            headers,
            with: AppleGrandSlamResponse.sessionHeaders(from: response)
        )
    }
    // swiftlint:enable function_body_length cyclomatic_complexity

    private static func urlFromBag(_ keys: [String], bag: [String: String], fallback: String) -> URL? {
        for key in keys {
            guard let rawURL = bag[key],
                  let url = secureHTTPSURL(rawURL) else {
                continue
            }
            return url
        }
        return secureHTTPSURL(fallback)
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
        var headers = anisette.headers
        headers["Content-Type"] = "text/x-xml-plist"
        headers["Accept"] = "text/x-xml-plist"
        headers["User-Agent"] = anisette.userAgent
        headers["X-MMe-Client-Info"] = anisette.clientInfo
        headers["X-Xcode-Version"] = Self.xcodeClientInfoVersion
        headers["X-Apple-App-Info"] = "com.apple.gs.xcode.auth"
        for (name, value) in sessionHeaders { headers[name] = value }
        let (data, response) = try await Self.httpRequest(url: url, method: "POST", headers: headers, body: body)
        let parsed = (try? Self.parseApplePlistOrJSON(data)) ?? [:]
        let resp = (parsed["Response"] as? [String: Any]) ?? parsed
        let status = resp["Status"] as? [String: Any]
        let rawCode: String? = {
            if let value = status?["ec"] as? String { return value }
            if let value = status?["ec"] as? NSNumber { return value.stringValue }
            if let value = resp["ec"] as? String { return value }
            if let value = resp["ec"] as? NSNumber { return value.stringValue }
            return nil
        }()
        let reason = (status?["em"] as? String) ?? (resp["em"] as? String)
        let authStatus = (status?["au"] as? String) ?? (resp["au"] as? String)
        let isTwoFactorChallenge = rawCode == "-20101"
            || authStatus == "aklab"
            || authStatus == "trustedDeviceSecondaryAuth"
            || authStatus == "secondaryAuth"
        if let rawCode, rawCode != "0", !isTwoFactorChallenge {
            throw AppleIDAuthenticationError(
                httpStatusCode: response.statusCode,
                grandSlamCode: rawCode,
                reason: reason
            )
        }
        guard (200..<300).contains(response.statusCode) else {
            throw AppleIDAuthenticationError(
                httpStatusCode: response.statusCode,
                grandSlamCode: rawCode,
                reason: reason
            )
        }
        guard !parsed.isEmpty else {
            throw KagiError.unavailable("Apple returned an unreadable GrandSlam response.")
        }
        return AppleGrandSlamResponse(
            payload: resp,
            sessionHeaders: AppleGrandSlamResponse.sessionHeaders(from: response)
        )
    }
}
