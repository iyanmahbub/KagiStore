//
//  AppleIDGrandSlamSRPExchange.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import CommonCrypto
import CryptoKit
import Foundation

/// Inputs for one GrandSlam SRP-6a round trip. Password is consumed only to
/// derive SRP proofs; it is never serialized into a request or emitted to logs.
struct GrandSlamSRPRequest {
    let email: String
    let password: String
    let serviceURL: URL
    let anisette: AnisetteHeaderBundle
    var sessionHeaders: [String: String] = [:]
}

/// One completed SRP exchange. The session key and proof are sensitive and
/// must remain transient; they are never included in diagnostics.
struct GrandSlamSRPExchange: Sendable {
    /// Property-list bytes keep mutable Foundation containers within the
    /// authorization actor while the exchange crosses async boundaries.
    let responseData: Data
    let authStatus: String?
    let requiresTwoFactor: Bool
    let srpSessionKey: Data
    let clientPublicKey: Data
    let clientProof: Data
    let sessionHeaders: [String: String]
}

/// Injectable, two-request GrandSlam SRP client. It does not retain account
/// credentials or log request/response bodies.
struct AppleIDGrandSlamSRPExchange {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    private let transport: Transport
    private let requestTimeout: TimeInterval

    init(requestTimeout: TimeInterval = 25, transport: Transport? = nil) {
        self.requestTimeout = max(1, requestTimeout)
        self.transport =
            transport ?? { request in
                // GrandSlam requests are isolated from shared cookie/cache state.
                // Session continuity is carried explicitly by validated Apple headers.
                let configuration = URLSessionConfiguration.ephemeral
                configuration.httpCookieStorage = nil
                configuration.httpShouldSetCookies = false
                configuration.urlCache = nil
                configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
                configuration.timeoutIntervalForRequest = max(1, request.timeoutInterval)
                configuration.timeoutIntervalForResource = max(1, request.timeoutInterval)
                let session = URLSession(configuration: configuration)
                defer { session.invalidateAndCancel() }
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse else {
                    throw AppleIDServiceError.unavailable("Apple GrandSlam returned a non-HTTP response.")
                }
                return (data, http)
            }
    }

    func perform(_ request: GrandSlamSRPRequest) async throws -> GrandSlamSRPExchange {
        guard let serviceURL = AnisetteGenerator.secureHTTPSURL(request.serviceURL.absoluteString) else {
            throw AppleIDServiceError.invalidInput("Apple GrandSlam endpoint must be an Apple HTTPS URL.")
        }
        let normalizedEmail = request.email
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard !normalizedEmail.isEmpty, !request.password.isEmpty
        else {
            throw AppleIDServiceError.invalidInput("Apple ID email and password are required.")
        }

        let modulus = Self.modulus
        let generator = Data(repeating: 0, count: modulus.count - 1) + Data([0x02])
        let cryptoSession = try GrandSlamSRPCryptoSession(modulus: modulus)
        let clientPublic = cryptoSession.clientPublic
        let clientParameters = Self.clientParameters(for: request.anisette)
        let initPayload = GrandSlamSRPFrame.initial(
            email: normalizedEmail,
            publicKey: clientPublic,
            clientParameters: clientParameters)
        let initResult = try await send(
            url: serviceURL,
            payload: initPayload,
            anisette: request.anisette,
            sessionHeaders: request.sessionHeaders,
            operation: "init")
        let initResponse = initResult.payload

        guard let salt = AppleGrandSlamResponse.binaryValue(initResponse["s"]),
            (1...1024).contains(salt.count),
            let serverPublic = AppleGrandSlamResponse.binaryValue(initResponse["B"]),
            (1...modulus.count).contains(serverPublic.count),
            let iterations = (initResponse["i"] as? NSNumber)?.intValue,
            (1...1_000_000).contains(iterations),
            let cookie = initResponse["c"] as? String, !cookie.isEmpty
        else {
            throw AppleIDServiceError.unavailable("Apple GrandSlam SRP challenge was incomplete or invalid.")
        }
        let protocolName = (initResponse["sp"] as? String) ?? "s2k"
        guard protocolName == "s2k" || protocolName == "s2k_fo" else {
            throw AppleIDServiceError.unavailable("Apple requested an unsupported GrandSlam password protocol.")
        }

        let passwordDigest = Data(CryptoKit.SHA256.hash(data: Data(request.password.utf8)))
        let pbkdfPassword: Data
        if protocolName == "s2k_fo" {
            pbkdfPassword = Data(passwordDigest.map { String(format: "%02x", $0) }.joined().utf8)
        } else {
            pbkdfPassword = passwordDigest
        }
        let passwordKey = try Self.pbkdf2SHA256(password: pbkdfPassword, salt: salt, iterations: iterations)
        let inner = Data(CryptoKit.SHA256.hash(data: Data([0x3A]) + passwordKey))
        let verifierExponent = Data(CryptoKit.SHA256.hash(data: salt + inner))
        let multiplier = Data(CryptoKit.SHA256.hash(data: modulus + generator))
        let scrambling = Data(CryptoKit.SHA256.hash(data: clientPublic + serverPublic))
        let sessionKey = try cryptoSession.finish(
            serverPublic: serverPublic,
            verifierExponent: verifierExponent,
            multiplier: multiplier,
            scramblingParameter: scrambling)

        let hashN = [UInt8](CryptoKit.SHA256.hash(data: modulus))
        let hashG = [UInt8](CryptoKit.SHA256.hash(data: generator))
        let xorNG = Data(zip(hashN, hashG).map { $0.0 ^ $0.1 })
        let hashUser = Data(CryptoKit.SHA256.hash(data: Data(normalizedEmail.utf8)))
        let clientProof = Data(
            CryptoKit.SHA256.hash(
                data: xorNG + hashUser + salt + clientPublic + serverPublic + sessionKey))
        let completePayload = GrandSlamSRPFrame.completion(
            email: normalizedEmail,
            proof: clientProof,
            cookie: cookie,
            clientParameters: clientParameters)
        let initSessionHeaders = AppleGrandSlamResponse.merging(
            request.sessionHeaders,
            with: initResult.sessionHeaders)
        let complete = try await send(
            url: serviceURL,
            payload: completePayload,
            anisette: request.anisette,
            sessionHeaders: initSessionHeaders,
            operation: "complete")
        let isTwoFactor = AppleGrandSlamResponse.isTwoFactorChallenge(complete.payload)
        let isContinuation = AppleGrandSlamResponse.isPostVerificationContinuation(
            complete.payload,
            sessionHeaders: AppleGrandSlamResponse.merging(
                initSessionHeaders,
                with: complete.sessionHeaders))
        if !isTwoFactor && !isContinuation,
            !AppleGrandSlamResponse.serverProofMatches(
                AppleGrandSlamResponse.binaryValue(complete.payload["M2"]),
                clientPublicKey: clientPublic,
                clientProof: clientProof,
                sessionKey: sessionKey)
        {
            throw AppleIDServiceError.unavailable("Apple GrandSlam server proof was missing or invalid.")
        }

        let responseData = try PropertyListSerialization.data(
            fromPropertyList: complete.payload,
            format: .binary,
            options: 0)
        let status = complete.payload["Status"] as? [String: Any]
        let authStatus = (status?["au"] as? String) ?? (complete.payload["au"] as? String)
        return GrandSlamSRPExchange(
            responseData: responseData,
            authStatus: authStatus,
            requiresTwoFactor: isTwoFactor,
            srpSessionKey: sessionKey,
            clientPublicKey: clientPublic,
            clientProof: clientProof,
            sessionHeaders: AppleGrandSlamResponse.merging(
                initSessionHeaders,
                with: complete.sessionHeaders))
    }

    private func send(
        url: URL,
        payload: [String: Any],
        anisette: AnisetteHeaderBundle,
        sessionHeaders: [String: String],
        operation: String
    ) async throws -> GrandSlamHTTPResult {
        let body = try PropertyListSerialization.data(fromPropertyList: payload, format: .xml, options: 0)
        var headers = anisette.headers
        headers["Content-Type"] = "text/x-xml-plist"
        headers["Accept"] = "text/x-xml-plist"
        headers["User-Agent"] = anisette.userAgent
        headers["X-MMe-Client-Info"] = anisette.clientInfo
        headers["X-Xcode-Version"] = Self.xcodeClientInfoVersion
        headers["X-Apple-App-Info"] = "com.apple.gs.xcode.auth"
        for (name, value) in AppleGrandSlamResponse.sessionHeadersOnly(from: sessionHeaders) {
            headers[name] = value
        }
        var urlRequest = URLRequest(url: url, timeoutInterval: requestTimeout)
        urlRequest.httpMethod = "POST"
        urlRequest.httpShouldHandleCookies = false
        urlRequest.httpBody = body
        for (name, value) in headers { urlRequest.setValue(value, forHTTPHeaderField: name) }

        var data = Data()
        var response: HTTPURLResponse?
        for attempt in 0..<Self.maximumTransientHTTPAttempts {
            do {
                let result = try await transport(urlRequest)
                data = result.0
                response = result.1
            } catch {
                // Transport errors are not blindly retried: only explicit
                // gateway/service HTTP responses have a bounded retry policy.
                throw error
            }
            guard let statusCode = response?.statusCode,
                Self.shouldRetryTransientHTTPStatus(statusCode),
                attempt + 1 < Self.maximumTransientHTTPAttempts
            else { break }
            try await Task.sleep(for: .milliseconds(250 * (1 << attempt)))
        }
        guard let response else {
            throw AppleIDServiceError.unavailable("Apple GrandSlam did not return an HTTP response.")
        }
        let responseSessionHeaders = AppleGrandSlamResponse.sessionHeaders(from: response)
        let availableSessionHeaders = AppleGrandSlamResponse.merging(
            sessionHeaders,
            with: responseSessionHeaders)
        let parsed = (try? AnisetteGenerator.propertyList(from: data)) ?? [:]
        let payloadResponse = (parsed["Response"] as? [String: Any]) ?? parsed
        try Self.validateResponse(
            payloadResponse, operation: operation, statusCode: response.statusCode,
            sessionHeaders: availableSessionHeaders)
        guard (200..<300).contains(response.statusCode) else {
            let details = AppleGrandSlamResponse.statusDetails(in: payloadResponse)
            throw AppleIDAuthenticationError(
                httpStatusCode: response.statusCode,
                grandSlamCode: details.code,
                reason: AppleGrandSlamResponse.rejectionReason(code: details.code, message: details.message))
        }
        guard !parsed.isEmpty else {
            throw AppleIDServiceError.unavailable("Apple GrandSlam returned an unreadable response.")
        }
        return GrandSlamHTTPResult(
            payload: payloadResponse,
            sessionHeaders: AppleGrandSlamResponse.sessionHeaders(from: response))
    }

    static let maximumTransientHTTPAttempts = 3

    /// Only retry temporary gateway/service failures. Authentication failures,
    /// rate limits, malformed replies and transport errors remain non-retryable.
    static func shouldRetryTransientHTTPStatus(_ statusCode: Int) -> Bool {
        [502, 503, 504].contains(statusCode)
    }

    private static func validateResponse(
        _ payload: [String: Any],
        operation: String,
        statusCode: Int,
        sessionHeaders: [String: String]
    ) throws {
        let details = AppleGrandSlamResponse.statusDetails(in: payload)
        let isChallenge = operation == "complete" && AppleGrandSlamResponse.isTwoFactorChallenge(payload)
        let isContinuation =
            operation == "complete"
            && AppleGrandSlamResponse.isPostVerificationContinuation(payload, sessionHeaders: sessionHeaders)
        let isHTTPFailure = !(200..<300).contains(statusCode)
        let rejectedCode =
            AppleGrandSlamResponse.isNonzeroStatusCode(details.code)
            || details.message?.localizedCaseInsensitiveContains("bad_request") == true
        guard !isHTTPFailure && (!rejectedCode || isChallenge || isContinuation) else {
            throw AppleIDAuthenticationError(
                httpStatusCode: statusCode,
                grandSlamCode: details.code,
                reason: AppleGrandSlamResponse.rejectionReason(code: details.code, message: details.message))
        }
    }

    private static func clientParameters(for anisette: AnisetteHeaderBundle) -> [String: Any] {
        var parameters: [String: Any] = [
            "bootstrap": true,
            "icscrec": true,
            "pbe": false,
            "prkgen": true,
            "svct": "iCloud",
            "loc": "en_US",
        ]
        for (name, value) in anisette.headers { parameters[name] = value }
        return parameters
    }

    private static func pbkdf2SHA256(password: Data, salt: Data, iterations: Int) throws -> Data {
        var derived = Data(count: 32)
        let status: Int32 = derived.withUnsafeMutableBytes { output in
            password.withUnsafeBytes { pass in
                salt.withUnsafeBytes { saltBytes in
                    guard let output = output.bindMemory(to: UInt8.self).baseAddress,
                        let pass = pass.bindMemory(to: Int8.self).baseAddress,
                        let salt = saltBytes.bindMemory(to: UInt8.self).baseAddress
                    else { return -1 }
                    return CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2), pass, password.count,
                        salt, saltBytes.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                        UInt32(iterations), output, 32)
                }
            }
        }
        guard status == kCCSuccess else {
            throw AppleIDServiceError.unavailable("GrandSlam password derivation failed.")
        }
        return derived
    }

    private static let xcodeClientInfoVersion = "27.0 (27A5218g)"

    /// RFC 5054 2048-bit group used by GrandSlam's s2k exchange.
    private static let modulus = Data(
        hex: [
            "AC6BDB41324A9A9BF166DE5E1389582FAF72B6651987EE07FC3192943DB5",
            "6050A37329CBB4A099ED8193E0757767A13DD52312AB4B03310DCD7F48A9",
            "DA04FD50E8083969EDB767B0CF6095179A163AB3661A05FBD5FAAAE82918",
            "A9962F0B93B855F97993EC975EEAA80D740ADBF4FF747359D041D5C33EA7",
            "1D281E446B14773BCA97B43A23FB801676BD207A436C6481F1D2B9078717",
            "461A5B9D32E688F87748544523B524B0D57D5EA77A2775D2ECFA032CFBDB",
            "F52FB3786160279004E57AE6AF874E7303CE53299CCC041C7BC308D82A56",
            "98F3A8D0C38271AE35F8E9DBFBB694B5C803D89F7AE435DE236D525F5475",
            "9B65E372FCD68EF20FA7111F9E4AFF73",
        ].joined())
}

private struct GrandSlamHTTPResult {
    let payload: [String: Any]
    let sessionHeaders: [String: String]
}

private extension Data {
    init(hex: String) {
        var bytes: [UInt8] = []
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else {
                self = Data()
                return
            }
            bytes.append(byte)
            index = next
        }
        self = Data(bytes)
    }
}
