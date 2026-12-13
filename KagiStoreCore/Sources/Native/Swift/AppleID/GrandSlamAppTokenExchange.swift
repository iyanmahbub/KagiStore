// Copyright (c) KagiStore. All rights reserved.

import CryptoKit
import Foundation

struct GrandSlamAppTokenExchange {
    static let appIdentifier = "com.apple.gs.xcode.auth"

    /// Returns the login session's own Anisette snapshot for the token exchange and Developer Services.
    ///
    /// Apple checks the machine headers against the `X-Mme-Client-Info` and `User-Agent` that the
    /// Anisette server reported with them, so both travel with the snapshot instead of being swapped
    /// for a fixed client identity. Only blank values fall back to the generator defaults.
    static func developerServiceAnisette(from sessionSnapshot: AnisetteHeaderBundle) -> AnisetteHeaderBundle {
        AnisetteHeaderBundle(
            clientInfo: nonBlank(sessionSnapshot.clientInfo) ?? AnisetteGenerator.fallbackClientInfo,
            userAgent: nonBlank(sessionSnapshot.userAgent) ?? AnisetteGenerator.fallbackUserAgent,
            headers: sessionSnapshot.headers
        )
    }

    private static func nonBlank(_ value: String) -> String? {
        value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : value
    }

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

    static func normalizedADSID(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The account identifier is sent as an HTTP header value, so it must be non-empty and free of
    /// whitespace and control characters.
    static func isHeaderSafeIdentifier(_ value: String) -> Bool {
        !value.isEmpty
            && value.rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.union(.controlCharacters)) == nil
    }

    static func developerPortalHeaders(
        anisette sessionSnapshot: AnisetteHeaderBundle,
        adsid: String,
        xcodeToken: String
    ) -> [String: String] {
        let developerProfile = developerServiceAnisette(from: sessionSnapshot)
        var headers = developerProfile.headers
        headers["Content-Type"] = "text/x-xml-plist"
        headers["Accept"] = "text/x-xml-plist"
        headers["User-Agent"] = developerProfile.userAgent
        headers["X-MMe-Client-Info"] = developerProfile.clientInfo
        headers["X-Xcode-Version"] = AppleIDSigningService.xcodeClientInfoVersion
        headers["X-Apple-App-Info"] = appIdentifier
        headers["X-Apple-I-Identity-Id"] = normalizedADSID(adsid)
        // GrandSlam returns the opaque token value; Developer Services expects it raw, not as a Bearer token.
        headers["X-Apple-GS-Token"] = xcodeToken
        headers["Accept-Language"] = "en-us"
        return headers
    }

    static func requestPayload(
        adsid: String,
        idmsToken: String,
        sessionKey: Data,
        sessionCookie: Data,
        clientParameters: [String: Any]
    ) -> [String: Any] {
        let normalizedADSID = normalizedADSID(adsid)
        let checksumInput = Data(("apptokens" + normalizedADSID + appIdentifier).utf8)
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
            "u": normalizedADSID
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
