// Copyright (c) KagiStore. All rights reserved.

import CryptoKit
import Foundation
import KagiFoundation
import OpenSSL

/// Everything one SRP-6a round trip needs. The Anisette snapshot is the login session's single
/// machine identity and is shared by every exchange of that login.
struct GrandSlamSRPRequest {
    let email: String
    let password: String
    let serviceURL: URL
    let anisette: AnisetteHeaderBundle
    var sessionHeaders: [String: String]
}

/// The decoded outcome of one SRP-6a `init` + `complete` round trip.
struct GrandSlamSRPExchange {
    let response: [String: Any]
    let srpSessionKey: Data
    let clientPublicKey: Data
    let clientProof: Data
    let sessionHeaders: [String: String]

    var authStatus: String? {
        let status = response["Status"] as? [String: Any]
        return (status?["au"] as? String) ?? (response["au"] as? String)
    }
}

extension AppleIDSigningService {
    // The SRP-6a transcript is intentionally kept together for auditability.
    // swiftlint:disable function_body_length
    func performGrandSlamSRPExchange(_ request: GrandSlamSRPRequest) async throws -> GrandSlamSRPExchange {
        let email = request.email
        let password = request.password
        let gsServiceURL = request.serviceURL
        let anisette = request.anisette
        let initialSessionHeaders = request.sessionHeaders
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
        return GrandSlamSRPExchange(
            response: completeResp,
            srpSessionKey: sessionKeyK,
            clientPublicKey: bytesA,
            clientProof: m1,
            sessionHeaders: sessionHeaders
        )
    }
    // swiftlint:enable function_body_length
}
