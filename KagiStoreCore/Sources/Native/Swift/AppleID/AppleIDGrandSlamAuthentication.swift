// Copyright (c) KagiStore. All rights reserved.

import CryptoKit
import Foundation
import KagiFoundation
import OpenSSL
import Security
import Storage

struct GrandSlamAppTokenExchange {
    static let appIdentifier = "com.apple.gs.xcode.auth"

    static func requestPayload(
        adsid: String,
        idmsToken: String,
        sessionKey: Data,
        sessionCookie: Data,
        clientParameters: [String: Any]
    ) -> [String: Any] {
        let checksumInput = Data(("apptokens" + adsid + appIdentifier).utf8)
        let checksum = Data(HMAC<SHA256>.authenticationCode(
            for: checksumInput,
            using: SymmetricKey(data: sessionKey)
        ))
        return [
            "app": [appIdentifier],
            "c": sessionCookie,
            "checksum": checksum,
            "cpd": clientParameters,
            "o": "apptokens",
            "t": idmsToken,
            "u": adsid
        ]
    }

    static func tokenDecryptionKey(sessionKey: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(
            for: Data("apptokens".utf8),
            using: SymmetricKey(data: sessionKey)
        ))
    }
}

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

    static func grandSlamSessionMaterial(from payload: [String: Any]) throws -> GrandSlamSessionMaterial {
        guard let adsid = (payload["adsid"] as? String)
                ?? (payload["dsid"] as? String)
                ?? (payload["gsid"] as? String),
              let idmsToken = (payload["GsIdmsToken"] as? String) ?? (payload["idmsToken"] as? String),
              let sessionKey = payload["sk"] as? Data,
              let sessionCookie = payload["c"] as? Data else {
            throw KagiError.unavailable("Decrypted Apple session data is incomplete.")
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
    // The SRP-6a transcript is intentionally kept together for auditability.
    // swiftlint:disable function_body_length cyclomatic_complexity
    // These inputs are the complete, independently auditable SRP-6a request context.
    // swiftlint:disable:next function_parameter_count
    func performGrandSlamSRP(
        email: String,
        password: String,
        gsServiceURL: URL,
        urlBag: [String: String],
        anisette: AnisetteHeaderBundle,
        refreshAnisette: @escaping AppleIDAnisetteRefreshProvider,
        verificationCodeProvider: AppleIDVerificationCodeProvider,
        initialSessionHeaders: [String: String] = [:]
    ) async throws -> GrandSlamTokens {
        await recordAppleID(
            operation: "grand-slam-srp",
            stage: "started",
            severity: .info,
            summary: "Starting Apple GrandSlam SRP authentication."
        )
        // RFC 5054 2048-bit group N and g = 2 via OpenSSL BIGNUM
        let nHex = [
            "AC6BDB41324A9A9BF166DE5E1389582FAF72B6651987EE07FC3192943DB5",
            "6050A37329CBB4A099ED8193E0757767A13DD52312AB4B03310DCD7F48A9",
            "DA04FD50E8083969EDB767B0CF6095179A163AB3661A05FBD5FAAAE82918",
            "A9962F0B93B855F97993EC975EEAA80D740ADBF4FF747359D041D5C33EA7",
            "1D281E446B14773BCA97B43A23FB801676BD207A436C6481F1D2B9078717",
            "461A5B9D32E688F87748544523B524B0D57D5EA77A2775D2ECFA032CFBDB",
            "F52FB3786160279004E57AE6AF874E7303CE53299CCC041C7BC308D82A56",
            "98F3A8D0C38271AE35F8E9DBFBB694B5C803D89F7AE435DE236D525F5475",
            "9B65E372FCD68EF20FA7111F9E4AFF73"
        ].joined()
        var bnN: OpaquePointer?
        _ = nHex.withCString { BN_hex2bn(&bnN, $0) }
        // RFC 5054 SRP-6a notation — N, g, a, and A are the protocol's own symbols.
        // swiftlint:disable identifier_name
        guard let N = bnN,
              let g = BN_new(),
              let a = BN_new(),
              let A = BN_new(),
              let ctx = BN_CTX_new() else {
            if let bnN { BN_free(bnN) }
            throw KagiError.unavailable("Failed to initialize SRP-6a big-integer parameters.")
        }
        defer {
            BN_free(N)
            BN_free(g)
            BN_free(a)
            BN_free(A)
            BN_CTX_free(ctx)
        }

        _ = BN_set_word(g, 2)
        _ = BN_rand(a, 256, BN_RAND_TOP_ANY, BN_RAND_BOTTOM_ANY)
        _ = BN_mod_exp(A, g, a, N, ctx)

        let bytesA = Self.bnToPaddedData(A, length: 256)
        let bytesN = Self.bnToPaddedData(N, length: 256)
        var bytesG = Data(repeating: 0, count: 255)
        bytesG.append(0x02)
        // swiftlint:enable identifier_name

        let cpd = Self.grandSlamClientParameters(anisette: anisette)

        let initReq: [String: Any] = [
            "Header": ["Version": "1.0.1"],
            "Request": [
                "A2k": bytesA,
                "cpd": cpd,
                "o": "init",
                "ps": ["s2k", "s2k_fo"],
                "u": email
            ]
        ]

        let initResult = try await sendGrandSlamRequest(
            url: gsServiceURL,
            payload: initReq,
            anisette: anisette,
            sessionHeaders: initialSessionHeaders
        )
        let initResp = initResult.payload
        guard let salt = initResp["s"] as? Data,
              let serverB = initResp["B"] as? Data,
              let iterations = (initResp["i"] as? NSNumber)?.intValue,
              let cookie = initResp["c"] as? String else {
            throw KagiError.unavailable("Apple GrandSlam SRP challenge missed required parameters.")
        }
        let proto = (initResp["sp"] as? String) ?? "s2k"

        let passwordHash = Data(SHA256.hash(data: Data(password.utf8)))
        let pbkdfInput: Data
        if proto == "s2k_fo" {
            let hexString = passwordHash.map { String(format: "%02x", $0) }.joined()
            pbkdfInput = Data(hexString.utf8)
        } else {
            pbkdfInput = passwordHash
        }
        let derivedKey = try Self.pbkdf2SHA256(password: pbkdfInput, salt: salt, iterations: iterations, keyLength: 32)
        let xHash = Self.srpVerifierExponent(salt: salt, passwordKey: derivedKey)

        var kInput = Data()
        kInput.append(bytesN)
        kInput.append(bytesG)
        let kHash = Data(SHA256.hash(data: kInput))

        var uInput = Data()
        uInput.append(bytesA)
        uInput.append(serverB)
        let uHash = Data(SHA256.hash(data: uInput))

        // RFC 5054 SRP-6a notation — B, x, k, u, and S are the protocol's own symbols.
        // swiftlint:disable identifier_name
        guard let B = Self.dataToBN(serverB),
              let x = Self.dataToBN(xHash),
              let k = Self.dataToBN(kHash),
              let u = Self.dataToBN(uHash),
              let gx = BN_new(),
              let kgx = BN_new(),
              let diff = BN_new(),
              let ux = BN_new(),
              let exp = BN_new(),
              let S = BN_new() else {
            throw KagiError.unavailable("Failed to allocate SRP-6a shared secret registers.")
        }
        defer {
            BN_free(B); BN_free(x); BN_free(k); BN_free(u)
            BN_free(gx); BN_free(kgx); BN_free(diff); BN_free(ux); BN_free(exp); BN_free(S)
        }

        _ = BN_mod_exp(gx, g, x, N, ctx)
        _ = BN_mod_mul(kgx, k, gx, N, ctx)
        _ = BN_mod_sub(diff, B, kgx, N, ctx)
        _ = BN_mul(ux, u, x, ctx)
        _ = BN_add(exp, a, ux)
        _ = BN_mod_exp(S, diff, exp, N, ctx)

        let bytesS = Self.bnToPaddedData(S, length: 256)
        // swiftlint:enable identifier_name
        let sessionKeyK = Data(SHA256.hash(data: bytesS))

        let hashN = Data(SHA256.hash(data: bytesN))
        let hashG = Data(SHA256.hash(data: bytesG))
        var xorNG = Data(count: 32)
        for idx in 0..<32 {
            xorNG[idx] = hashN[idx] ^ hashG[idx]
        }
        let hashUser = Data(SHA256.hash(data: Data(email.utf8)))
        var m1Input = Data()
        m1Input.append(xorNG)
        m1Input.append(hashUser)
        m1Input.append(salt)
        m1Input.append(bytesA)
        m1Input.append(serverB)
        m1Input.append(sessionKeyK)
        let m1 = Data(SHA256.hash(data: m1Input))

        let completeReq: [String: Any] = [
            "Header": ["Version": "1.0.1"],
            "Request": [
                "M1": m1,
                "c": cookie,
                "cpd": cpd,
                "o": "complete",
                "u": email
            ]
        ]

        let initSessionHeaders = AppleGrandSlamResponse.merging(
            initialSessionHeaders,
            with: initResult.sessionHeaders
        )
        let completeResult = try await sendGrandSlamRequest(
            url: gsServiceURL,
            payload: completeReq,
            anisette: anisette,
            sessionHeaders: initSessionHeaders
        )
        let completeResp = completeResult.payload
        let sessionHeaders = AppleGrandSlamResponse.merging(
            initSessionHeaders,
            with: completeResult.sessionHeaders
        )
        let status = completeResp["Status"] as? [String: Any]
        let authStatus = (status?["au"] as? String) ?? (completeResp["au"] as? String)
        var verifiedSessionMaterial: GrandSlamSessionMaterial?
        var verifiedSessionHeaders: [String: String]?
        if AppleGrandSlamResponse.isTwoFactorChallenge(completeResp) {
            guard let spdEncrypted = completeResp["spd"] as? Data else {
                throw KagiError.unavailable("Apple's verification challenge did not include session data.")
            }
            let extraKey = Data(HMAC<SHA256>.authenticationCode(
                for: Data("extra data key:".utf8), using: SymmetricKey(data: sessionKeyK)
            ))
            let extraIV = Data(HMAC<SHA256>.authenticationCode(
                for: Data("extra data iv:".utf8), using: SymmetricKey(data: sessionKeyK)
            ).prefix(16))
            let decryptedSPD = try Self.aesCBCDecrypt(ciphertext: spdEncrypted, key: extraKey, iv: extraIV)
            let challengeSession = try Self.grandSlamSessionMaterial(from: Self.parseApplePlistOrJSON(decryptedSPD))
            let verifiedHeaders = try await completeTwoFactorChallenge(
                adsid: challengeSession.adsid,
                idmsToken: challengeSession.idmsToken,
                sentViaSMS: authStatus == "secondaryAuth",
                urlBag: urlBag,
                anisette: anisette,
                refreshAnisette: refreshAnisette,
                sessionHeaders: sessionHeaders,
                codeProvider: verificationCodeProvider
            )
            // The verified challenge's SPD is the app-token session; continue directly with it.
            verifiedSessionMaterial = challengeSession
            verifiedSessionHeaders = verifiedHeaders
        }

        let continuationHeaders = verifiedSessionHeaders ?? initialSessionHeaders
        let postVerificationContinuation = AppleGrandSlamResponse.isPostVerificationContinuation(
            completeResp,
            sessionHeaders: continuationHeaders
        )
        if verifiedSessionMaterial == nil && !postVerificationContinuation {
            let expectedM2 = Data(SHA256.hash(data: bytesA + m1 + sessionKeyK))
            if let serverM2 = completeResp["M2"] as? Data {
                guard serverM2 == expectedM2 else {
                    throw KagiError.unavailable("Apple GrandSlam server proof (M2) was invalid.")
                }
            } else {
                throw KagiError.unavailable("Apple GrandSlam server proof (M2) was missing.")
            }
        }
        let sessionMaterial: GrandSlamSessionMaterial
        if let verifiedSessionMaterial {
            sessionMaterial = verifiedSessionMaterial
        } else {
            guard let spdEncrypted = completeResp["spd"] as? Data else {
                throw KagiError.unavailable("Apple GrandSlam sign-in did not return session payload data.")
            }
            let extraKey = Data(HMAC<SHA256>.authenticationCode(
                for: Data("extra data key:".utf8), using: SymmetricKey(data: sessionKeyK)
            ))
            let extraIV = Data(HMAC<SHA256>.authenticationCode(
                for: Data("extra data iv:".utf8), using: SymmetricKey(data: sessionKeyK)
            ).prefix(16))
            let decryptedSPD = try Self.aesCBCDecrypt(ciphertext: spdEncrypted, key: extraKey, iv: extraIV)
            let spdDict = try Self.parseApplePlistOrJSON(decryptedSPD)
            sessionMaterial = try Self.grandSlamSessionMaterial(from: spdDict)
        }
        let adsid = sessionMaterial.adsid
        let idmsToken = sessionMaterial.idmsToken
        let sk = sessionMaterial.sessionKey
        let cVal = sessionMaterial.sessionCookie

        let didCompleteTwoFactor = verifiedSessionMaterial != nil
        await recordAppleID(
            operation: "xcode-token-exchange",
            stage: "started",
            severity: .info,
            summary: "Requesting the Xcode developer token from Apple GrandSlam."
        )
        do {
            // Refresh the one-time Anisette password while retaining the verified GrandSlam session.
            let appTokenAnisette = anisette.refreshed(using: try await refreshAnisette())
            var appTokenClientParameters = cpd
            for (name, value) in appTokenAnisette.headers { appTokenClientParameters[name] = value }
            let appKeyName = GrandSlamAppTokenExchange.appIdentifier
            let appTokensReq: [String: Any] = [
                "Header": ["Version": "1.0.1"],
                "Request": GrandSlamAppTokenExchange.requestPayload(
                    adsid: adsid,
                    idmsToken: idmsToken,
                    sessionKey: sk,
                    sessionCookie: cVal,
                    clientParameters: appTokenClientParameters
                )
            ]
            let tokensResult = try await sendGrandSlamRequest(
                url: gsServiceURL,
                payload: appTokensReq,
                anisette: appTokenAnisette,
                sessionHeaders: verifiedSessionHeaders ?? sessionHeaders
            )
            let tokensResp = tokensResult.payload
            guard let encryptedTokens = tokensResp["et"] as? Data else {
                throw KagiError.unavailable("Apple GrandSlam did not issue an Xcode developer token.")
            }
            let tokenKey = GrandSlamAppTokenExchange.tokenDecryptionKey(sessionKey: sk)
            let decryptedTokens = try Self.aesGCMTokenDecrypt(blob: encryptedTokens, key: tokenKey)
            let tokensDict = try Self.parseApplePlistOrJSON(decryptedTokens)
            guard let tokenGroup = (tokensDict["t"] as? [String: Any])?[appKeyName] as? [String: Any],
                  let xcodeToken = tokenGroup["token"] as? String else {
                throw KagiError.unavailable("Missing com.apple.gs.xcode.auth token in decrypted GrandSlam response.")
            }

            await recordAppleID(
                operation: "xcode-token-exchange",
                stage: "completed",
                severity: .info,
                summary: "Apple issued the Xcode developer token."
            )
            await recordAppleID(
                operation: "grand-slam-srp",
                stage: "completed",
                severity: .info,
                summary: "Apple GrandSlam authentication completed."
            )
            return GrandSlamTokens(
                adsid: adsid,
                idmsToken: idmsToken,
                xcodeToken: xcodeToken,
                completedTwoFactor: didCompleteTwoFactor
            )
        } catch {
            await recordAppleIDFailure("xcode-token-exchange", stage: "failed", error: error)
            guard didCompleteTwoFactor else { throw error }
            throw AppleIDPostVerificationError(stage: "GrandSlam token exchange", underlying: error)
        }
    }
    // swiftlint:enable function_body_length cyclomatic_complexity
}
