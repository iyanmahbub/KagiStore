//
//  PKCS12FallbackTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// The PBES2 fallback path: OpenSSL 3 writes defaults that
/// `SecPKCS12Import` refuses with `errSecDecode`, and the fallback reader
/// has to open them, verify the MAC, and reject wrong passwords.
final class PKCS12FallbackTests: XCTestCase {
    /// `openssl pkcs12 -export` with AES-256-CBC bags and an HMAC-SHA-256
    /// MAC, password `correct-horse`.
    private static let pbes2Archive = Data(
        base64Encoded:
            "MIIKPwIBAzCCCfUGCSqGSIb3DQEHAaCCCeYEggniMIIJ3jCCBFIGCSqGSIb3DQEHBqCCBEMwggQ/"
            + "AgEAMIIEOAYJKoZIhvcNAQcBMFcGCSqGSIb3DQEFDTBKMCkGCSqGSIb3DQEFDDAcBAiwUGVKZybh"
            + "5QICCAAwDAYIKoZIhvcNAgkFADAdBglghkgBZQMEASoEEMMtDcR2sjb8Pj9M3zRg6pSAggPQ1PuG"
            + "wE7iXxDs9tV8o72I2vAVg92P8DPG+LAEui4iS+bynJeuzLV0irKXHfB1VoFEqrnlHei+bL9jIy2q"
            + "2GTxBY3NVhdgEdhQ5pEXD9bRBglIfhudCD3yrNeRpK/B0nm4YtsDE8elSrroBWXHFNA+9pBVuBY/"
            + "/JEBxLLCcregU3SHUU33mESfxXb3IawMxzme3uoCAt5KLlWrdUbd+GzwJRFwGlNjobJYuVBhT5Ez"
            + "+Ytc23wd9Nvspcs9IddJx5SOhTzJNqqtrLsjdE3R+7hOoN77FLDYY5qmkcNGX1h2VOqfCXeglRwK"
            + "vchlHMGfle1ySVrXprfoo7a5mirDAauPObIwiIHXrIvSgcV6ysx9i+xQ57Dq1cuGX1C/24f9Y4K5"
            + "4pSFMmp0huFZ/vDZ/cmYbKeeN1PDTKLNtY0kpMNX+eZXqRN6zdMgdGvnUCatRCIM+nWgYekH6mA0"
            + "Gg2F24hp5/HrNh0CpN3cJ7NEBjNE2Mqu2yvzEcudzvAX2SZcy1vyQOrLCeVuLYDbMV8+BvNdcwlA"
            + "PB6+rFwoFY5ol8XT9TrKSHdTdTKOtsEpOPazLIYpSFXbkaw8+Bju6UrziWzH8FWuxPT1A+gLWVn1"
            + "kXngqXr2san3I4FA3qZbx/HCE6Iy+fbShTMEvA9+b9Xr3wVifS0LJ4OBY31FYjejf1pXrmbR6lqD"
            + "IaxsSzkLTw2510PtH5eC3tDStGNrUfsThstFhUYlTrJPXy38oU3ZNnw1WEwKDLFCrG1DEq2L7DSM"
            + "PZG0+q6yTbIibFZcpiAohWHHuHQHtzNCRRhAnc5mV7i1Tu4IERUEZbcYTVV8ylY8jmwoUc3p0gC1"
            + "4QzQzE49O8OCaO970MwIrgPvp6Ai91WQR9v6E1PAvgXsL66CgUjtsigXB3So3nf0dbV+Hv+MdJIe"
            + "CAVI8GwtUBT7z35Gxp+pcpP5BWdMEY3RPlaB3eG2kHQc43sI4Oc+KXugbVn7q8+0BKChMOv7DEBK"
            + "T/Wj/+SPeNu+iPO+b3l34hrupbTr7n/xLlGZlOHrGrMXIfdSJJSmBadWfjXniAhharUWQxWAQA2v"
            + "rtOKMx6fhcKoosEh5HxhYjm8hIC05tXPQMICf+MOwjVoztUAuU9UhPurynp0TAOwgdw58Olv7aoo"
            + "NyOjtwi3e5h3Jyp1LCoitDe1VdiuZCxwQdBui+9eZ6jurnXnThW3CKEk362IE6STG/Fuo8CgNCtd"
            + "qlRwvfxbdNDS0mu+YJzGUhMXevHbIy7qrPfsK3AAxzmyiJ8JqWxmjpd2ToZioICWt37ghWFoOg1k"
            + "MMoLzjCCBYQGCSqGSIb3DQEHAaCCBXUEggVxMIIFbTCCBWkGCyqGSIb3DQEMCgECoIIFMTCCBS0w"
            + "VwYJKoZIhvcNAQUNMEowKQYJKoZIhvcNAQUMMBwECHkfGem36GCyAgIIADAMBggqhkiG9w0CCQUA"
            + "MB0GCWCGSAFlAwQBKgQQ6KPTnv5tHIoihDXJBqUb3gSCBNBXxftqbhoQXpStDBCoIZXJtpM4U1y6"
            + "iyrKK0tMdDHutAzj0zXbtGsetfHumPHZjSWaDJjrWROgnX0EYK+ka8vNIQv3MamBwI4XH9q+8A7J"
            + "t+rO0ihA7vVrYwiuMFre7pMvM3vsWk4LBFk2iij4B84KhgUvGnIK9HhcYBIWX6dRrqBdQN5uufP3"
            + "3FaKR1kXTGcO31gDcy7+MvKv2/6OV5dFrMVHGF3Pqy+tMUyVLhe3TUMQOQXLyqt17HcLy/G51s2u"
            + "yw3J9sILMaJ16A040CEmc4U9VXDURRhAifvzisOnaWIDrQLk89PNG+9ECDXv+aEX9UME6Xbxy7SM"
            + "dppUAgl69MDl0XoyfKHEvu+ya6bJ25xRRgHUo3wwkutF0Mm/8q9lXxZJVaLTwt/xepGm5ikPDSsM"
            + "B+h6gqQdsolArPA1gwcLCQQ1N+SqN7jRYwopZjfevfSjtwac01KZf/hD3h1vTCYlFoNH+M+6hGjP"
            + "hgQzUsCCvzOIuxMKA1Zf78FmhzGFGxN/wOzDvLlWzLW0f1OBkgh7E1IF7Rvk/FEbJlmys06Bio+x"
            + "c4loKQnxlLbvxYI3xxQGTnj3Eje8qEQMmGIioC0PNbTPnSkZpVc3drG6Z/N2MyxUZ6DZkNv8Ew9G"
            + "1/SU8ItSAZsx97BAEq87BvfD3bY/1EgiqV+yrHZB+P/MAXEEp5SvVGU+0Ze9bZlokgQExTR/+uwa"
            + "E8/x0wClAojJc0Sam2L2268SawlBPVSy2YgzTKPV5BKyp4puIvayLqjtGT2wI2G+xYYheEY+V5Jx"
            + "GxI3CPdU5Hl08AE0ZRLz1SooqAcGxKBuci6zwLbIu2DWkYI8MKKsevsrk62AYnLvYiuGZXTuFI2G"
            + "Kb1yjQSF0xhzv98UbOxAhe5c2rRvCBN+53xQEv/yoZTa/5oc7TsnJ1+HgwpEamoQFdfAsT+VnQkC"
            + "G/iNz5OIBeEP9FZTcsuiSHYk5vO3WjZijToLWRqT3nZjop0+711ZLPac596dZHpCpYDaRiksiffa"
            + "lHkpRkBIV2qHy5/jMcOzbHJwSW1N5F0m+z8gy1GjbNrJGZZRXjjMpO2U2HfKhAFncAeAFPxtJkpO"
            + "bhfksoCY0Xggf6HKLPJ6pWKZsyy0OfWbs/O93Z61Nc7yQrpVIS8FN9UJIayeeuTAFfNnFKSAIK6F"
            + "fn6NmLwY+apINnfrK4LR/hTeICfed2vJo1EHx8fZdxVMAsG/Z4+AbUSJ8Qqj9rmGfeMeZkJbFBvv"
            + "AkhBYm+G1ArEjlViCzWaSpbV5GcIw0DWlamVQ/NetiG25TtUoHaP6FZgpgYKb68Opq7T2+CEa4wJ"
            + "4RbevDPLHg/LLHlN9tFdcmHDBcSGpFRULAUKu/Hidmd/pUs0IZsZgNtw9deRnz2GwCAv9I7kBcuE"
            + "mBp/4kYb28fWWft2tSI3LAT9jGBzu96LkBIROlecGBnTARXCKzG38TVQwzEoQmre0TjcEVnv/mwa"
            + "qCSakZpU99Ylh6FON8ZsJhD/31Gfr5l2QMuzf8ZagOgLFjkKcqN579VIbS1TspigewXMZQp7CIo2"
            + "SbFfztELQS6cC53htDdXCBybK9O0GiXcan9yPvHL14x6L+yNDwnA9k1kjT8tuSzv0GV3bOAEHG9q"
            + "PrPeLDtq3BUcl/yZLTElMCMGCSqGSIb3DQEJFTEWBBTKI2cBkXpkKh6+86wEuBhmujIXbDBBMDEw"
            + "DQYJYIZIAWUDBAIBBQAEIJBoW6mySHEEcCFBlUu/lsGY5OJfy2pSAd7jkgUAyxKCBAgPUbV2rhpN" + "EwICCAA=")!

    /// The same key and certificate with unencrypted bags (direct
    /// `keyBag` path), password `plain-bag`.
    private static let plainBagArchive = Data(
        base64Encoded:
            "MIIJSgIBAzCCCRAGCSqGSIb3DQEHAaCCCQEEggj9MIII+TCCA9wGCSqGSIb3DQEHAaCCA80EggPJ"
            + "MIIDxTCCA8EGCyqGSIb3DQEMCgEDoIIDiTCCA4UGCiqGSIb3DQEJFgGgggN1BIIDcTCCA20wggJV"
            + "oAMCAQICFCDPGSNHvtI0LAltoYox/O4kr9I/MA0GCSqGSIb3DQEBCwUAMEYxIDAeBgNVBAMMF0th"
            + "Z2lTdG9yZSBGYWxsYmFjayBUZXN0MRUwEwYDVQQKDAxFeGFtcGxlIFRlYW0xCzAJBgNVBAYTAlVT"
            + "MB4XDTI2MTIxOTE3NDkxMFoXDTM2MTIxNjE3NDkxMFowRjEgMB4GA1UEAwwXS2FnaVN0b3JlIEZh"
            + "bGxiYWNrIFRlc3QxFTATBgNVBAoMDEV4YW1wbGUgVGVhbTELMAkGA1UEBhMCVVMwggEiMA0GCSqG"
            + "SIb3DQEBAQUAA4IBDwAwggEKAoIBAQCws4KSn+Bzt04EPekQJ2nRxoDHQoEmwOxLUcIPmYg8Gtuc"
            + "D1Hhdrvb+CyOd/bNhgm/yVth44L8c3juv5EhBASV9S3m4ffnw/wTfJPs4IXzTPGcVS0huwSuV88H"
            + "GhMmELaTc5o6Yw2+sm+eMHauqKXiJoUbzhKFA0x6oN9xDbZMlYblRF4O0g8l6xqD0k7W64eclOOY"
            + "HAdvLr9dnSOEhV9HqthrOzc2FQVEtSVdYPn6ZaBgmZHl3pzaRNrcazGtt5M3g9mhkkGpGH/RD/6M"
            + "A+AlEgvIsF3AEB0RlMSU/Q3gCIY3u5vpg64uGM9vSbFDrG1zqq3M1qh3kQv9yi5Z0A47AgMBAAGj"
            + "UzBRMB0GA1UdDgQWBBTGvahXksT71USTjwurj6yBGsltxjAfBgNVHSMEGDAWgBTGvahXksT71UST"
            + "jwurj6yBGsltxjAPBgNVHRMBAf8EBTADAQH/MA0GCSqGSIb3DQEBCwUAA4IBAQCRVe4qchlU81x0"
            + "xrKbqOtMqCa0mw0NxFKpSvL6HG3AxVq1B8U2qTqn/KJ+js6N1mk6hrel6UHskovhb4zIM4NxDmI0"
            + "+FaAOiAPOuAy/lUJglRWYaEUyW0vHSb9+9yrRTemo3lMa9tHK1lu64IIqqjsrU2BEvTUR42/I1VQ"
            + "zno+EpEGS7ZpX9qYVLagAKYoThuVkgd50EAc+a6Z66Ld5g+ZcfViw3+MKBP0tjgnqjoBakKiKK3R"
            + "hciwkNg5saRDEHV885xDpktsRUtIpSntjw8eucCyCHaPfBgdpsXdQ+T2GzG9jwn2eHQ1VL2WyoU6"
            + "q3QJb7fKgLkHHB1JJ2acEdEdMSUwIwYJKoZIhvcNAQkVMRYEFMojZwGRemQqHr7zrAS4GGa6Mhds"
            + "MIIFFQYJKoZIhvcNAQcBoIIFBgSCBQIwggT+MIIE+gYLKoZIhvcNAQwKAQGgggTCMIIEvgIBADAN"
            + "BgkqhkiG9w0BAQEFAASCBKgwggSkAgEAAoIBAQCws4KSn+Bzt04EPekQJ2nRxoDHQoEmwOxLUcIP"
            + "mYg8GtucD1Hhdrvb+CyOd/bNhgm/yVth44L8c3juv5EhBASV9S3m4ffnw/wTfJPs4IXzTPGcVS0h"
            + "uwSuV88HGhMmELaTc5o6Yw2+sm+eMHauqKXiJoUbzhKFA0x6oN9xDbZMlYblRF4O0g8l6xqD0k7W"
            + "64eclOOYHAdvLr9dnSOEhV9HqthrOzc2FQVEtSVdYPn6ZaBgmZHl3pzaRNrcazGtt5M3g9mhkkGp"
            + "GH/RD/6MA+AlEgvIsF3AEB0RlMSU/Q3gCIY3u5vpg64uGM9vSbFDrG1zqq3M1qh3kQv9yi5Z0A47"
            + "AgMBAAECggEACZA9oefrQvgJzer34Trw3DytHZu417sbTtxG74c0u2QMvL6LhPNjKX2eE7vkbK0z"
            + "e+DPBFZG8ZjiU7Gkji/ke6VAbb2PKEkQLJHSg8CHH2rrrLVjcu7nSvRPrSe5H5dJ+mMIVt6jkM2h"
            + "guNGmR9hkwLYs2+MywwpqH1qenjug+iAxMAtdXUchg2rq0B38lwS+dhEyrUS76iGUP920r+4zdHY"
            + "2Huzo+sbhXRuD0yzAdylNtTdT9W6nRAImhkJ/3pZ113p2rNo6EE6fwi57mMYY3drSVwRpF2/y2JP"
            + "WVbCun/Fr4vgU8TGevP/GN5zwxa+hF6viVndr4WsL2LKn/WHKQKBgQDlfXrsP8xYcaDEV1jKh6y1"
            + "0g3eKGLbL4sO/JJrtoitNdqRBQRRgs65UZtHGqVvG25C5uqJXipsLZTsM/0in8VVxuE42Au0DO35"
            + "gCd+FpxAtH95uH94il2KHT29Ru1lD40GlTodVFCBuo3KgE5YiDMUVJJw+DAyLYybGr38uc2pvwKB"
            + "gQDFHPJaFwKvCr2Lu3DXd0zef+HXiSNdtPXliIllS3Uvil5puuglmfW4GOxvD4G1jql7+Go90OKQ"
            + "wLRuZVWVw/FsTRJDyH8A0sqyLb5a2RMfptxsCy9zpjAlBjtCzSatjyENN26Fm/oQ+Qeo2YGwPWwY"
            + "u/xQK6mik2RhgnsfvnSihQKBgENNbYNjonY9vLxYMX4UFB6un8qLZZKKeunGQNq+CY9iv9rP8dhF"
            + "2IKY4EUWF3ZiQQ/10MrAhwh6xbYP+SjyWlkxnlOhaK1BLXmCkBJ2ZxTC2q/D3/5l9dDPio+8AVsm"
            + "GGHZ2dVIKOQi5fqBbnigWPqZYukmoFvW5+mFCjrX8uzZAoGBALQzdHRcGP4Bqat3HwA8dq/q5YLw"
            + "Qr7GUw8WtdU/GNDvhMTQNK87g2JclropyQE8fUFyp13/+0Eui0VpqsaSLcI+63XAdCtCikA+hYn0"
            + "bgE/wL+dsjHeOqF+gurdNoDxGtxEUuwe3oxpvlDlGCUQ4iPyqAZ7BEg2y0xBx2IL8gEpAoGBAKdr"
            + "CDW9WxegX8JQ9o0lZxhciZ2TKuweQs/Q+eO7rnVmQNcMKDlcjd/4NNi8gsHw7kOOdzC96qeWg5Pk"
            + "DlecQcj+gLCTvyrE4N9I8YYlZCJfy203xIKmEPcMGKCQdx3PtFzu4aHIiNpjccms6w+OE/yzicS3"
            + "EP8a0kStL/r6HVPkMSUwIwYJKoZIhvcNAQkVMRYEFMojZwGRemQqHr7zrAS4GGa6MhdsMDEwITAJ"
            + "BgUrDgMCGgUABBTq4clhnoMNO4ME3gG1/qTl3mq3DwQIOo+w0k7x6IcCAggA")!

    func testPrivateKeySelectsItsCertificateInsteadOfFirstCertificate() throws {
        let matching = try PKCS12FallbackReader.parse(
            Self.pbes2Archive, password: "correct-horse")
        let unrelated = try PKCS12FallbackReader.parse(
            Self.plainBagArchive, password: "plain-bag")

        let selected = try PKCS12FallbackReader.selectLeafCertificate(
            certificates: [unrelated.leafCertificate, matching.leafCertificate],
            certificateIDs: [Data(), Data()],
            keyID: nil,
            privateKeyPKCS1: matching.privateKeyPKCS1)

        XCTAssertEqual(selected, 1)
    }

    func testPrivateKeyCannotBeBoundToAnUnrelatedCertificate() throws {
        let first = try PKCS12FallbackReader.parse(
            Self.pbes2Archive, password: "correct-horse")
        let second = try PKCS12FallbackReader.parse(
            Self.plainBagArchive, password: "plain-bag")

        XCTAssertThrowsError(
            try PKCS12FallbackReader.selectLeafCertificate(
                certificates: [first.leafCertificate],
                certificateIDs: [Data()],
                keyID: nil,
                privateKeyPKCS1: second.privateKeyPKCS1)
        ) { error in
            XCTAssertEqual(
                error as? PKCS12FallbackReader.ReaderError,
                .certificateKeyMismatch)
        }
    }

    func testLocalKeyIDCannotOverridePublicKeyMismatch() throws {
        let matching = try PKCS12FallbackReader.parse(
            Self.pbes2Archive, password: "correct-horse")
        let unrelated = try PKCS12FallbackReader.parse(
            Self.plainBagArchive, password: "plain-bag")
        let keyID = Data("p12-key".utf8)

        XCTAssertThrowsError(
            try PKCS12FallbackReader.selectLeafCertificate(
                certificates: [unrelated.leafCertificate, matching.leafCertificate],
                certificateIDs: [keyID, Data("other".utf8)],
                keyID: keyID,
                privateKeyPKCS1: matching.privateKeyPKCS1)
        ) { error in
            XCTAssertEqual(
                error as? PKCS12FallbackReader.ReaderError,
                .certificateKeyMismatch)
        }
    }

    func testPBES2ArchiveParses() throws {
        let parsed = try PKCS12FallbackReader.parse(
            Self.pbes2Archive, password: "correct-horse")
        XCTAssertFalse(parsed.leafCertificate.isEmpty)
        XCTAssertFalse(parsed.privateKeyPKCS1.isEmpty)
        let fields = try CertificateFields.parse(parsed.leafCertificate)
        XCTAssertEqual(fields.commonName, "KagiStore Fallback Test")
        // PKCS#1 RSAPrivateKey is a DER SEQUENCE.
        XCTAssertEqual(parsed.privateKeyPKCS1.first, 0x30)
    }

    func testWrongPasswordIsReportedAsSuch() {
        XCTAssertThrowsError(
            try PKCS12FallbackReader.parse(Self.pbes2Archive, password: "nope")
        ) { error in
            XCTAssertEqual(
                error as? PKCS12FallbackReader.ReaderError,
                .wrongPassword)
        }
    }

    func testCorruptedMACFailsClosed() throws {
        var corrupted = Self.pbes2Archive
        // Flip a byte inside the authenticated safe — the MAC covers it.
        corrupted[500] ^= 0xFF
        XCTAssertThrowsError(
            try PKCS12FallbackReader.parse(corrupted, password: "correct-horse")
        ) { error in
            XCTAssertEqual(
                error as? PKCS12FallbackReader.ReaderError,
                .wrongPassword)
        }
    }

    func testUnencryptedBagsUseTheDirectKeyPath() throws {
        let parsed = try PKCS12FallbackReader.parse(
            Self.plainBagArchive, password: "plain-bag")
        let fields = try CertificateFields.parse(parsed.leafCertificate)
        XCTAssertEqual(fields.commonName, "KagiStore Fallback Test")
    }

    func testImportFromAcceptsPBES2Archive() throws {
        let identity = try PKCS12Identity.importFrom(
            Self.pbes2Archive, password: "correct-horse")
        XCTAssertEqual(identity.commonName, "KagiStore Fallback Test")
        XCTAssertTrue(identity.certificateKeyMatchVerified)
        #if canImport(Security)
            XCTAssertNotNil(identity.privateKey)
            guard case .available(algorithm: "RSA") = identity.signingKeyStatus else {
                return XCTFail("The imported RSA private key should be available to the signer")
            }
            // Native SecPKCS12Import returns a platform identity directly;
            // PBES2 fallback persists the extracted key under the certificate tag.
            XCTAssertTrue(
                identity.identity != nil
                    || KeychainPrivateKeyStore.containsKey(for: identity.certificateDER))
            try KeychainPrivateKeyStore.deleteKey(for: identity.certificateDER)
        #endif
    }

    func testImportFromReportsWrongPassword() {
        XCTAssertThrowsError(
            try PKCS12Identity.importFrom(Self.pbes2Archive, password: "wrong")
        ) { error in
            XCTAssertEqual(error as? PKCS12Identity.ImportError, .badPassword)
        }
    }

    func testAESCBCDecryptMatchesTheStandardVector() throws {
        // NIST SP 800-38A F.2.1 — AES-128-CBC, one block.
        let key = [UInt8](hex: "2b7e151628aed2a6abf7158809cf4f3c")
        let iv = [UInt8](hex: "000102030405060708090a0b0c0d0e0f")
        let ciphertext = [UInt8](
            hex:
                "7649abac8119b246cee98e9b12e9197d8964e0b149c10b7b682e6e39aaeb731c")
        let plaintext = try PKCS12FallbackReader.aesCBCDecrypt(
            key: key, iv: iv, ciphertext: ciphertext)
        XCTAssertEqual(
            [UInt8](plaintext),
            [UInt8](hex: "6bc1bee22e409f96e93d7e117393172a"))
    }
}

private extension Array where Element == UInt8 {
    init(hex: String) {
        var bytes: [UInt8] = []
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            bytes.append(UInt8(hex[index..<next], radix: 16)!)
            index = next
        }
        self = bytes
    }
}
