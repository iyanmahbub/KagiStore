// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import Storage

extension AppleIDSigningService {
    // MARK: - GrandSlam SRP-6a

    static func grandSlamClientParameters(anisette: AnisetteHeaderBundle) -> [String: Any] {
        var parameters: [String: Any] = [
            "bootstrap": true,
            "icscrec": true,
            "pbe": false,
            "prkgen": true,
            "svct": "iCloud",
            "loc": "en_US"
        ]
        for (name, value) in anisette.headers { parameters[name] = value }
        return parameters
    }

    func fetchGrandSlamURLBag(anisette: AnisetteHeaderBundle) async throws -> [String: String] {
        guard let url = URL(string: "https://gsa.apple.com/grandslam/GsService2/lookup") else {
            throw KagiError.invalidInput("Invalid GrandSlam lookup URL.")
        }
        var headers = anisette.headers
        headers["User-Agent"] = anisette.userAgent
        headers["X-MMe-Client-Info"] = anisette.clientInfo
        headers["X-Xcode-Version"] = Self.xcodeClientInfoVersion
        headers["X-Apple-App-Info"] = "com.apple.gs.xcode.auth"
        let (data, response) = try await Self.httpRequest(url: url, method: "GET", headers: headers)
        guard (200..<300).contains(response.statusCode) else {
            throw AppleIDAuthenticationError(
                httpStatusCode: response.statusCode,
                grandSlamCode: nil,
                reason: "GrandSlam authentication endpoint lookup rejected the request."
            )
        }
        let plist = try Self.parseApplePlistOrJSON(data)
        guard let reportedURLs = plist["urls"] as? [String: Any] else {
            throw KagiError.unavailable("Unable to read Apple GrandSlam URL bag.")
        }
        let urls = reportedURLs.compactMapValues { $0 as? String }
        guard let serviceURL = urls["gsService"],
              Self.secureHTTPSURL(serviceURL) != nil else {
            throw KagiError.unavailable("Apple GrandSlam URL bag is missing a valid authentication endpoint.")
        }
        return urls
    }

    struct GrandSlamTokens {
        var adsid: String
        var idmsToken: String
        var xcodeToken: String
        var completedTwoFactor: Bool
    }

    struct GrandSlamSessionMaterial: Equatable {
        let adsid: String
        let idmsToken: String
        let sessionKey: Data
        let sessionCookie: Data
    }

    /// Validates a decrypted SPD: a header-safe account identifier (string or numeric), the IDMS token,
    /// the 32-byte session key and the session cookie (plist data or base64 text).
    static func grandSlamSessionMaterial(from payload: [String: Any]) throws -> GrandSlamSessionMaterial {
        let invalid = KagiError.unavailable("Decrypted Apple session data is incomplete or invalid. Sign in again.")
        let adsid = ["adsid", "dsid", "gsid"].lazy
            .compactMap { AppleGrandSlamResponse.textValue(payload[$0]) }
            .first { !$0.isEmpty }
        let idmsToken = ["GsIdmsToken", "idmsToken"].lazy
            .compactMap { AppleGrandSlamResponse.textValue(payload[$0]) }
            .first { !$0.isEmpty }
        guard let adsid, GrandSlamAppTokenExchange.isHeaderSafeIdentifier(adsid),
              let idmsToken,
              let sessionKey = AppleGrandSlamResponse.binaryValue(payload["sk"]), sessionKey.count == 32,
              let sessionCookie = AppleGrandSlamResponse.binaryValue(payload["c"]), !sessionCookie.isEmpty else {
            throw invalid
        }
        return GrandSlamSessionMaterial(
            adsid: adsid,
            idmsToken: idmsToken,
            sessionKey: sessionKey,
            sessionCookie: sessionCookie
        )
    }
}

extension AppleIDSigningService {
    // These inputs are the complete, independently auditable GrandSlam sign-in context.
    // swiftlint:disable:next function_parameter_count
    func performGrandSlamSRP(
        email: String,
        password: String,
        gsServiceURL: URL,
        urlBag: [String: String],
        anisette: AnisetteHeaderBundle,
        verificationCodeProvider: AppleIDVerificationCodeProvider,
        progressHandler: AppleIDSignInProgressHandler? = nil,
        initialSessionHeaders: [String: String] = [:]
    ) async throws -> GrandSlamTokens {
        await recordAppleID(
            operation: "grand-slam-srp",
            stage: "started",
            severity: .info,
            summary: "Starting Apple GrandSlam SRP authentication."
        )
        let request = GrandSlamSRPRequest(
            email: email,
            password: password,
            serviceURL: gsServiceURL,
            anisette: anisette,
            sessionHeaders: initialSessionHeaders
        )
        let exchange = try await performGrandSlamSRPExchange(request)
        let session: GrandSlamAuthenticatedSession
        if AppleGrandSlamResponse.isTwoFactorChallenge(exchange.response) {
            session = try await resolveTwoFactorSession(
                challenge: exchange,
                request: request,
                urlBag: urlBag,
                codeProvider: verificationCodeProvider,
                progressHandler: progressHandler
            )
        } else {
            session = try await authenticatedSession(from: exchange, completedTwoFactor: false)
            await progressHandler?(.completed(.appleIDAuthentication))
            await progressHandler?(.completed(.twoFactorSecurityCheck))
        }
        return try await exchangeXcodeToken(for: session, request: request, progressHandler: progressHandler)
    }
}
