// Copyright (c) KagiStore. All rights reserved.

import CryptoKit
import Foundation

struct GrandSlamAppTokenExchange {
    static let appIdentifier = "com.apple.gs.xcode.auth"

    static func serviceURL(from urlBag: [String: String]) -> URL? {
        guard let value = urlBag["gsService"] else { return nil }
        return AppleIDSigningService.secureHTTPSURL(value)
    }

    static func requestHeaders(
        anisette: AnisetteHeaderBundle,
        sessionHeaders: [String: String]
    ) -> [String: String] {
        var headers = anisette.headers
        headers["Content-Type"] = "text/x-xml-plist"
        headers["Accept"] = "text/x-xml-plist"
        headers["User-Agent"] = anisette.userAgent
        headers["X-MMe-Client-Info"] = anisette.clientInfo
        headers["X-Xcode-Version"] = AppleIDSigningService.xcodeClientInfoVersion
        headers["X-Apple-App-Info"] = appIdentifier
        for (name, value) in sessionHeaders { headers[name] = value }
        return headers
    }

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

    /// Derives the CBC material for the SRP-complete `spd` payload from SRP's K value.
    static func sessionPayloadDecryptionMaterial(srpKey: Data) -> (key: Data, iv: Data) {
        let symmetricKey = SymmetricKey(data: srpKey)
        let key = Data(HMAC<SHA256>.authenticationCode(
            for: Data("extra data key:".utf8),
            using: symmetricKey
        ))
        let iv = Data(HMAC<SHA256>.authenticationCode(
            for: Data("extra data iv:".utf8),
            using: symmetricKey
        ).prefix(16))
        return (key, iv)
    }

    /// GrandSlam `et` blobs use the SPD-provided `sk` directly rather than another HMAC key.
    static func tokenDecryptionKey(sessionKey: Data) -> Data {
        sessionKey
    }
}
