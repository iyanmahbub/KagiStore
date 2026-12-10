// Copyright (c) KagiStore. All rights reserved.

import CryptoKit
import Foundation
import KagiFoundation
import Security
import Storage

extension AppleIDSigningService {
    // The trusted-device/SMS state machine is intentionally grouped by Apple protocol flow.
    // swiftlint:disable function_body_length
    // Apple challenge completion needs the session, endpoint bag, delivery mode, and callback.
    // swiftlint:disable:next function_parameter_count
    func completeTwoFactorChallenge(
        adsid: String,
        idmsToken: String,
        sentViaSMS: Bool,
        urlBag: [String: String],
        anisette: AnisetteHeaderBundle,
        codeProvider: AppleIDVerificationCodeProvider
    ) async throws {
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
        headers["Accept"] = "application/json"

        let submitURL: URL
        if sentViaSMS {
            guard let authURL = Self.urlFromBag(
                ["auth"],
                bag: urlBag,
                fallback: "https://gsa.apple.com/auth"
            ), let phoneURL = Self.urlFromBag(
                ["phoneNumberVerification", "verifyPhoneNumber"],
                bag: urlBag,
                fallback: "https://gsa.apple.com/auth/verify/phone"
            ), let codeURL = Self.urlFromBag(
                ["phoneNumberSecurityCode", "verifyPhoneNumberSecurityCode"],
                bag: urlBag,
                fallback: "https://gsa.apple.com/auth/verify/phone/securitycode"
            ) else {
                throw KagiError.unavailable("Apple's URL bag did not provide a valid SMS verification endpoint.")
            }
            let (_, authResponse) = try await Self.httpRequest(url: authURL, method: "GET", headers: headers)
            guard (200..<300).contains(authResponse.statusCode) else {
                throw KagiError.unavailable("Apple authentication rejected the SMS verification request.")
            }
            let phoneBody = try JSONSerialization.data(
                withJSONObject: ["phoneNumber": ["id": 1], "mode": "sms"]
            )
            let (_, phoneResponse) = try await Self.httpRequest(
                url: phoneURL,
                method: "PUT",
                headers: headers,
                body: phoneBody
            )
            guard (200..<300).contains(phoneResponse.statusCode) else {
                throw KagiError.unavailable("Apple could not send the SMS verification code.")
            }
            submitURL = codeURL
        } else {
            guard let triggerURL = Self.urlFromBag(
                ["trustedDeviceSecondaryAuth"],
                bag: urlBag,
                fallback: "https://gsa.apple.com/auth/verify/trusteddevice"
            ), let validateURL = Self.urlFromBag(
                ["validateCode"],
                bag: urlBag,
                fallback: "https://gsa.apple.com/grandslam/GsService2/validate"
            ) else {
                throw KagiError.unavailable(
                    "Apple's URL bag did not provide a valid trusted-device verification endpoint."
                )
            }
            let (_, triggerResponse) = try await Self.httpRequest(
                url: triggerURL,
                method: "GET",
                headers: headers
            )
            guard (200..<300).contains(triggerResponse.statusCode) else {
                throw KagiError.unavailable("Apple could not send a code to the trusted device.")
            }
            submitURL = validateURL
        }

        guard let rawCode = await codeProvider(sentViaSMS)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawCode.isEmpty else {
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

        if sentViaSMS {
            headers["Content-Type"] = "application/json"
            let body = try JSONSerialization.data(
                withJSONObject: ["securityCode": ["code": rawCode], "mode": "sms"]
            )
            let (_, response) = try await Self.httpRequest(
                url: submitURL,
                method: "POST",
                headers: headers,
                body: body
            )
            guard (200..<300).contains(response.statusCode) else {
                throw KagiError.invalidInput("Incorrect SMS verification code.")
            }
        } else {
            headers["X-Apple-HB-Token"] = Data("\(adsid):\(rawCode)".utf8).base64EncodedString()
            headers["Security-Code"] = rawCode
            let (_, response) = try await Self.httpRequest(url: submitURL, method: "GET", headers: headers)
            guard (200..<300).contains(response.statusCode) else {
                throw KagiError.invalidInput("Incorrect two-factor verification code.")
            }
        }
        await DiagnosticLogger.shared.record(
            domain: .certificates,
            operation: "apple-id-two-factor",
            stage: "verified",
            severity: .info,
            engineUsed: "Native",
            humanSummary: "Two-factor verification succeeded.",
            state: ["deliveryMethod": sentViaSMS ? "sms" : "trusted-device"]
        )
    }
    // swiftlint:enable function_body_length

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
        anisette: AnisetteHeaderBundle
    ) async throws -> [String: Any] {
        let body = try PropertyListSerialization.data(fromPropertyList: payload, format: .xml, options: 0)
        var headers = anisette.headers
        headers["Content-Type"] = "text/x-xml-plist"
        headers["Accept"] = "text/x-xml-plist"
        headers["User-Agent"] = anisette.userAgent
        headers["X-MMe-Client-Info"] = anisette.clientInfo
        headers["X-Xcode-Version"] = Self.xcodeClientInfoVersion
        headers["X-Apple-App-Info"] = "com.apple.gs.xcode.auth"
        let (data, response) = try await Self.httpRequest(url: url, method: "POST", headers: headers, body: body)
        let parsed = try Self.parseApplePlistOrJSON(data)
        let resp = (parsed["Response"] as? [String: Any]) ?? parsed
        if let status = resp["Status"] as? [String: Any],
           let ec = (status["ec"] as? NSNumber)?.intValue,
           ec != 0 {
            let em = (status["em"] as? String) ?? "Apple authentication error"
            if ec == -22406 || ec == -20101 {
                throw KagiError.invalidInput("Incorrect Apple ID email or password.")
            }
            throw KagiError.unavailable("\(em) (\(ec))")
        }
        if response.statusCode >= 500 {
            throw KagiError.unavailable("Apple authentication service returned HTTP \(response.statusCode).")
        }
        return resp
    }
}
