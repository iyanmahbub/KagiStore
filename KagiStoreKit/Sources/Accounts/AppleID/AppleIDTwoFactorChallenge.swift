//
//  AppleIDTwoFactorChallenge.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Apple verification delivery mode supported by the GrandSlam challenge response.
public enum AppleIDTwoFactorDelivery: Equatable, Sendable {
    case trustedDevice
    case sms
    case voiceCall
}

public struct AppleIDTwoFactorChallengePlan {
    public let delivery: AppleIDTwoFactorDelivery
    public let triggerRequests: [URLRequest]
    public let verificationURL: URL
    public let sessionHeaders: [String: String]
}

/// Builds request envelopes for the supported GrandSlam verification modes.
/// It constructs requests only; the account service owns network execution
/// and challenge state. Codes and tokens are never logged here.
public enum AppleIDTwoFactorChallenge {
    enum FramingError: Error, Equatable {
        case missingEndpoint
        case invalidEndpoint
        case invalidIdentity
        case invalidCode
        case invalidRequest
    }

    static func plan(
        delivery: AppleIDTwoFactorDelivery,
        urlBag: [String: String],
        adsid: String,
        idmsToken: String,
        anisette: AnisetteHeaderBundle,
        sessionHeaders: [String: String],
        phoneNumberID: Int = 1
    ) throws -> AppleIDTwoFactorChallengePlan {
        let identity = try identityToken(adsid: adsid, idmsToken: idmsToken)
        let commonHeaders = makeHeaders(
            anisette: anisette,
            identityToken: identity,
            sessionHeaders: sessionHeaders)
        switch delivery {
        case .trustedDevice:
            guard let triggerURL = secureEndpoint(["trustedDeviceSecondaryAuth"], in: urlBag),
                let verifyURL = secureEndpoint(["validateCode"], in: urlBag)
            else {
                throw FramingError.missingEndpoint
            }
            var trigger = URLRequest(url: triggerURL)
            trigger.httpMethod = "GET"
            apply(commonHeaders, to: &trigger)
            return AppleIDTwoFactorChallengePlan(
                delivery: delivery,
                triggerRequests: [trigger],
                verificationURL: verifyURL,
                sessionHeaders: AppleGrandSlamResponse.sessionHeadersOnly(from: sessionHeaders))
        case .sms, .voiceCall:
            guard let authURL = secureEndpoint(["auth"], in: urlBag),
                let phoneURL = secureEndpoint(["phoneNumberVerification", "verifyPhoneNumber"], in: urlBag),
                let verifyURL = secureEndpoint(["phoneNumberSecurityCode", "verifyPhoneNumberSecurityCode"], in: urlBag)
            else {
                throw FramingError.missingEndpoint
            }
            var auth = URLRequest(url: authURL)
            auth.httpMethod = "GET"
            apply(commonHeaders, to: &auth)
            var sendCode = URLRequest(url: phoneURL)
            sendCode.httpMethod = "PUT"
            sendCode.setValue("application/json", forHTTPHeaderField: "Content-Type")
            apply(commonHeaders, to: &sendCode)
            sendCode.httpBody = try JSONSerialization.data(
                withJSONObject: ["phoneNumber": ["id": phoneNumberID], "mode": delivery == .voiceCall ? "voice" : "sms"])
            return AppleIDTwoFactorChallengePlan(
                delivery: delivery,
                triggerRequests: [auth, sendCode],
                verificationURL: verifyURL,
                sessionHeaders: AppleGrandSlamResponse.sessionHeadersOnly(from: sessionHeaders))
        }
    }

    static func verificationRequest(
        delivery: AppleIDTwoFactorDelivery,
        code: String,
        adsid: String,
        idmsToken: String,
        verificationURL: URL,
        anisette: AnisetteHeaderBundle,
        sessionHeaders: [String: String],
        phoneNumberID: Int = 1
    ) throws -> URLRequest {
        let cleanCode = code.trimmingCharacters(in: .whitespaces)
        guard
            code.unicodeScalars.allSatisfy({
                !CharacterSet.controlCharacters.contains($0)
            }),
            (4...12).contains(cleanCode.count),
            cleanCode.allSatisfy({ $0.isASCII && $0.isNumber })
        else {
            throw FramingError.invalidCode
        }
        let identity = try identityToken(adsid: adsid, idmsToken: idmsToken)
        guard AnisetteGenerator.secureHTTPSURL(verificationURL.absoluteString) != nil else {
            throw FramingError.invalidEndpoint
        }
        var request = URLRequest(url: verificationURL)
        let headers = makeHeaders(
            anisette: anisette,
            identityToken: identity,
            sessionHeaders: sessionHeaders)
        apply(headers, to: &request)
        switch delivery {
        case .sms, .voiceCall:
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(
                withJSONObject: [
                    "securityCode": ["code": cleanCode], "phoneNumber": ["id": phoneNumberID],
                    "mode": delivery == .voiceCall ? "voice" : "sms",
                ])
        case .trustedDevice:
            request.httpMethod = "GET"
            request.setValue(
                Data("\(adsid):\(cleanCode)".utf8).base64EncodedString(),
                forHTTPHeaderField: "X-Apple-HB-Token")
            request.setValue(cleanCode, forHTTPHeaderField: "Security-Code")
        }
        return request
    }

    private static func identityToken(adsid: String, idmsToken: String) throws -> String {
        guard isHeaderSafe(adsid), isHeaderSafe(idmsToken) else { throw FramingError.invalidIdentity }
        return Data("\(adsid):\(idmsToken)".utf8).base64EncodedString()
    }

    private static func isHeaderSafe(_ value: String) -> Bool {
        !value.isEmpty
            && value.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil
    }

    private static func secureEndpoint(_ keys: [String], in bag: [String: String]) -> URL? {
        for key in keys {
            if let value = bag[key],
                let url = AnisetteGenerator.secureHTTPSURL(value)
            {
                return url
            }
        }
        return nil
    }

    private static func makeHeaders(
        anisette: AnisetteHeaderBundle,
        identityToken: String,
        sessionHeaders: [String: String]
    ) -> [String: String] {
        var headers = anisette.headers
        headers["User-Agent"] = anisette.userAgent
        headers["X-MMe-Client-Info"] = anisette.clientInfo
        headers["X-Apple-Identity-Token"] = identityToken
        headers["Accept"] = "application/json"
        for (name, value) in AppleGrandSlamResponse.sessionHeadersOnly(from: sessionHeaders) {
            headers[name] = value
        }
        return headers
    }

    private static func apply(_ headers: [String: String], to request: inout URLRequest) {
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
    }
}
