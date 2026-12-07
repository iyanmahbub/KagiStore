// Copyright (c) KagiStore. All rights reserved.

import CryptoKit
import Foundation
import KagiStoreDomain
import Security
import Signing
import Storage

// MARK: - Developer Portal Endpoints & SRP-6a Authentication

extension AppleIDSigningService {
    public func ensureDeviceRegistered(
        teamID: String,
        deviceUDID: String,
        deviceName: String,
        adsid: String,
        xcodeToken: String,
        anisette: AnisetteHeaderBundle
    ) async throws {
        let listResp = try await developerPortalAction(
            endpointPath: "/services/QH65B2/ios/listDevices.action",
            body: ["teamId": teamID],
            adsid: adsid,
            xcodeToken: xcodeToken,
            anisette: anisette
        )
        let devices = (listResp["devices"] as? [[String: Any]]) ?? []
        let alreadyRegistered = devices.contains { entry in
            guard let number = entry["deviceNumber"] as? String else { return false }
            return UDIDMatcher.normalizeUDID(number) == UDIDMatcher.normalizeUDID(deviceUDID)
        }
        guard !alreadyRegistered else { return }

        let cleanName = deviceName.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == " " }
        let safeDeviceName = String(String.UnicodeScalarView(cleanName)).trimmingCharacters(in: .whitespaces)
        _ = try await developerPortalAction(
            endpointPath: "/services/QH65B2/ios/addDevice.action",
            body: [
                "teamId": teamID,
                "deviceNumber": deviceUDID,
                "name": safeDeviceName.isEmpty ? "iOS Device" : safeDeviceName
            ],
            adsid: adsid,
            xcodeToken: xcodeToken,
            anisette: anisette
        )
    }

    public func ensureAppIDAndDownloadDevelopmentProfile(
        teamID: String,
        bundleIdentifier: String,
        appName: String,
        adsid: String,
        xcodeToken: String,
        anisette: AnisetteHeaderBundle
    ) async throws -> Data {
        let listResp = try await developerPortalAction(
            endpointPath: "/services/QH65B2/ios/listAppIds.action",
            body: ["teamId": teamID],
            adsid: adsid,
            xcodeToken: xcodeToken,
            anisette: anisette
        )
        let appIDs = (listResp["appIds"] as? [[String: Any]]) ?? []
        var appIdId = appIDs.first { ($0["identifier"] as? String) == bundleIdentifier }?["appIdId"] as? String

        if appIdId == nil {
            let cleanScalars = appName.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == " " }
            let cleanName = String(String.UnicodeScalarView(cleanScalars)).trimmingCharacters(in: .whitespaces)
            let addResp = try await developerPortalAction(
                endpointPath: "/services/QH65B2/ios/addAppId.action",
                body: [
                    "teamId": teamID,
                    "identifier": bundleIdentifier,
                    "name": cleanName.isEmpty ? "Sideloaded App" : cleanName
                ],
                adsid: adsid,
                xcodeToken: xcodeToken,
                anisette: anisette
            )
            appIdId = (addResp["appId"] as? [String: Any])?["appIdId"] as? String
        }

        guard let resolvedAppIdId = appIdId else {
            throw KagiError.unavailable(
            "Apple Developer Portal did not issue an App ID for \(bundleIdentifier). "
                + "Free accounts allow up to 10 App IDs every 7 days."
        )
        }

        let profResp = try await developerPortalAction(
            endpointPath: "/services/QH65B2/ios/downloadTeamProvisioningProfile.action",
            body: [
                "teamId": teamID,
                "appIdId": resolvedAppIdId
            ],
            adsid: adsid,
            xcodeToken: xcodeToken,
            anisette: anisette
        )

        guard let profileDict = profResp["provisioningProfile"] as? [String: Any],
              let encodedProfile = profileDict["encodedProfile"] as? Data,
              !encodedProfile.isEmpty else {
            throw KagiError.unavailable("Apple Developer Portal did not return a 7-day provisioning profile.")
        }

        return encodedProfile
    }

    func submitDevelopmentCSR(
        teamID: String,
        csrPEM: String,
        adsid: String,
        xcodeToken: String,
        anisette: AnisetteHeaderBundle
    ) async throws -> Data {
        let clientLabel = (Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String) ?? "iOS Signer"
        let submitResp = try await developerPortalAction(
            endpointPath: "/services/QH65B2/ios/submitDevelopmentCSR.action",
            body: [
                "teamId": teamID,
                "csrContent": csrPEM,
                "machineId": UUID().uuidString.uppercased(),
                "machineName": clientLabel
            ],
            adsid: adsid,
            xcodeToken: xcodeToken,
            anisette: anisette
        )

        if let certReq = submitResp["certRequest"] as? [String: Any],
           let certData = certReq["certContent"] as? Data,
           !certData.isEmpty {
            return certData
        }

        let certReq = (submitResp["certRequest"] as? [String: Any]) ?? [:]
        let requestID = (certReq["certRequestId"] as? String) ?? (certReq["certificateId"] as? String)

        for _ in 0..<4 {
            try await Task.sleep(for: .milliseconds(1200))
            let listResp = try await developerPortalAction(
                endpointPath: "/services/QH65B2/ios/listAllDevelopmentCerts.action",
                body: ["teamId": teamID],
                adsid: adsid,
                xcodeToken: xcodeToken,
                anisette: anisette
            )
            let certs = (listResp["certificates"] as? [[String: Any]]) ?? []
            if let matched = certs.first(where: { entry in
                if let requestID, (entry["certificateId"] as? String) == requestID { return true }
                return (entry["machineName"] as? String) == clientLabel
            }), let content = matched["certContent"] as? Data, !content.isEmpty {
                return content
            }
        }

        throw KagiError.unavailable("Apple Developer Portal accepted the CSR but did not return the signed X.509 certificate.")
    }

    func developerPortalAction(
        endpointPath: String,
        body: [String: Any],
        adsid: String,
        xcodeToken: String,
        anisette: AnisetteHeaderBundle
    ) async throws -> [String: Any] {
        let requestID = UUID().uuidString.uppercased()
        guard let url = URL(string: "https://developerservices2.apple.com\(endpointPath)?clientId=XABBG36SBA") else {
            throw KagiError.invalidInput("Invalid Apple Developer Portal endpoint.")
        }

        var payload = body
        payload["clientId"] = "XABBG36SBA"
        payload["protocolVersion"] = "QH65B2"
        payload["requestId"] = requestID

        let xmlBody = try PropertyListSerialization.data(fromPropertyList: payload, format: .xml, options: 0)
        var headers = anisette.headers
        headers["Content-Type"] = "text/x-xml-plist"
        headers["Accept"] = "text/x-xml-plist"
        headers["User-Agent"] = anisette.userAgent
        headers["X-MMe-Client-Info"] = anisette.clientInfo
        headers["X-Xcode-Version"] = Self.xcodeClientInfoVersion
        headers["X-Apple-App-Info"] = "com.apple.gs.xcode.auth"
        headers["X-Apple-I-Identity-Id"] = adsid
        headers["X-Apple-GS-Token"] = xcodeToken
        headers["Accept-Language"] = "en-us"

        let (data, response) = try await Self.httpRequest(url: url, method: "POST", headers: headers, body: xmlBody)
        if response.statusCode == 401 || response.statusCode == 403 {
            throw KagiError.unavailable("Apple Developer session expired or was rejected (HTTP \(response.statusCode)). Sign in again.")
        }
        guard (200..<300).contains(response.statusCode) else {
            let detail = (try? Self.parseApplePlistOrJSON(data))
                .flatMap { $0["userString"] as? String }
            throw KagiError.unavailable(
                detail ?? "Apple Developer Portal returned HTTP \(response.statusCode)."
            )
        }
        let dict = try Self.parseApplePlistOrJSON(data)
        if let resultCode = (dict["resultCode"] as? NSNumber)?.intValue, resultCode != 0 {
            if resultCode == 7460 {
                throw KagiError.unavailable(
                    "This Free Apple ID has reached Apple's 10-new-App-ID-per-7-days limit. "
                        + "Reuse an existing App ID or wait for Apple's weekly window to reset."
                )
            }
            let message = (dict["userString"] as? String)
                ?? (dict["resultString"] as? String)
                ?? "Developer Portal error \(resultCode)"
            throw KagiError.unavailable(message)
        }
        return dict
    }

    // MARK: - GrandSlam SRP-6a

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
            throw KagiError.unavailable("Apple GrandSlam lookup returned HTTP \(response.statusCode).")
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

    private struct GrandSlamTokens {
        var adsid: String
        var idmsToken: String
        var xcodeToken: String
    }

    func performGrandSlamSRP(
        email: String,
        password: String,
        gsServiceURL: URL,
        urlBag: [String: String],
        anisette: AnisetteHeaderBundle,
        verificationCodeProvider: AppleIDVerificationCodeProvider
    ) async throws -> GrandSlamTokens {
        // RFC 5054 2048-bit group N and g = 2 via OpenSSL BIGNUM
        let nHex =
            "AC6BDB41324A9A9BF166DE5E1389582FAF72B6651987EE07FC3192943DB56050A37329CBB4A099ED8193E0757767A13DD52312AB4B03310D" +
            "CD7F48A9DA04FD50E8083969EDB767B0CF6095179A163AB3661A05FBD5FAAAE82918A9962F0B93B855F97993EC975EEAA80D740ADBF4FF74" +
            "7359D041D5C33EA71D281E446B14773BCA97B43A23FB801676BD207A436C6481F1D2B9078717461A5B9D32E688F87748544523B524B0D57D" +
            "5EA77A2775D2ECFA032CFBDBF52FB3786160279004E57AE6AF874E7303CE53299CCC041C7BC308D82A5698F3A8D0C38271AE35F8E9DBFBB6" +
            "94B5C803D89F7AE435DE236D525F54759B65E372FCD68EF20FA7111F9E4AFF73"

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

        var cpd: [String: Any] = [
            "bootstrap": true,
            "icscrec": true,
            "pbe": false,
            "prkgen": true,
            "svct": "iCloud",
            "loc": "en_US"
        ]
        for (k, v) in anisette.headers { cpd[k] = v }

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

        let initResp = try await sendGrandSlamRequest(url: gsServiceURL, payload: initReq, anisette: anisette)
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
        var xInput = Data()
        xInput.append(salt)
        xInput.append(Data(":".utf8))
        xInput.append(derivedKey)
        let xHash = Data(SHA256.hash(data: Data(SHA256.hash(data: xInput))))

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

        let completeResp = try await sendGrandSlamRequest(url: gsServiceURL, payload: completeReq, anisette: anisette)
        guard let spdEncrypted = completeResp["spd"] as? Data else {
            throw KagiError.unavailable("Apple GrandSlam sign-in did not return session payload data.")
        }

        let extraKey = Data(HMAC<SHA256>.authenticationCode(for: Data("extra data key:".utf8), using: SymmetricKey(data: sessionKeyK)))
        let extraIV = Data(HMAC<SHA256>.authenticationCode(for: Data("extra data iv:".utf8), using: SymmetricKey(data: sessionKeyK)).prefix(16))
        let decryptedSPD = try Self.aesCBCDecrypt(ciphertext: spdEncrypted, key: extraKey, iv: extraIV)
        let spdDict = try Self.parseApplePlistOrJSON(decryptedSPD)

        guard let adsid = spdDict["adsid"] as? String,
              let idmsToken = spdDict["GsIdmsToken"] as? String,
              let sk = spdDict["sk"] as? Data,
              let cVal = spdDict["c"] as? Data else {
            throw KagiError.unavailable("Decrypted Apple session data is incomplete.")
        }

        let authStatus = (completeResp["Status"] as? [String: Any])?["au"] as? String
        if authStatus == "trustedDeviceSecondaryAuth" || authStatus == "secondaryAuth" {
            let sentSMS = (authStatus == "secondaryAuth")
            try await completeTwoFactorChallenge(
                adsid: adsid,
                idmsToken: idmsToken,
                sentViaSMS: sentSMS,
                urlBag: urlBag,
                anisette: anisette,
                codeProvider: verificationCodeProvider
            )
        }

        // Fetch com.apple.gs.xcode.auth token
        let appKeyName = "com.apple.gs.xcode.auth"
        var checksumInput = Data()
        checksumInput.append(sk)
        checksumInput.append(Data("apptokens".utf8))
        checksumInput.append(Data(adsid.utf8))
        checksumInput.append(Data(appKeyName.utf8))
        let checksum = Data(HMAC<SHA256>.authenticationCode(for: checksumInput, using: SymmetricKey(data: sk)))

        let appTokensReq: [String: Any] = [
            "Header": ["Version": "1.0.1"],
            "Request": [
                "app": [appKeyName],
                "c": cVal,
                "checksum": checksum,
                "cpd": cpd,
                "o": "apptokens",
                "t": idmsToken,
                "u": adsid
            ]
        ]
        let tokensResp = try await sendGrandSlamRequest(url: gsServiceURL, payload: appTokensReq, anisette: anisette)
        guard let encryptedTokens = tokensResp["et"] as? Data else {
            throw KagiError.unavailable("Apple GrandSlam did not issue an Xcode developer token.")
        }
        let tokenKey = Data(HMAC<SHA256>.authenticationCode(for: Data("apptokens".utf8), using: SymmetricKey(data: sk)))
        let decryptedTokens = try Self.aesGCMTokenDecrypt(blob: encryptedTokens, key: tokenKey)
        let tokensDict = try Self.parseApplePlistOrJSON(decryptedTokens)
        guard let tokenGroup = (tokensDict["t"] as? [String: Any])?[appKeyName] as? [String: Any],
              let xcodeToken = tokenGroup["token"] as? String else {
            throw KagiError.unavailable("Missing com.apple.gs.xcode.auth token in decrypted GrandSlam response.")
        }

        return GrandSlamTokens(adsid: adsid, idmsToken: idmsToken, xcodeToken: xcodeToken)
    }

    private func completeTwoFactorChallenge(
        adsid: String,
        idmsToken: String,
        sentViaSMS: Bool,
        urlBag: [String: String],
        anisette: AnisetteHeaderBundle,
        codeProvider: AppleIDVerificationCodeProvider
    ) async throws {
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
    }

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

    private static func secureHTTPSURL(_ rawURL: String) -> URL? {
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

    private func sendGrandSlamRequest(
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
