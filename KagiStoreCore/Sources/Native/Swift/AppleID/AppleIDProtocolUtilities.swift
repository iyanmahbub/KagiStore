// Copyright (c) KagiStore. All rights reserved.

import CommonCrypto
import CryptoKit
import Foundation
import KagiFoundation
import KagiStoreArchives
import OpenSSL
import Security
import Storage

// MARK: - Low-Level Crypto & Network Utilities

extension AppleIDSigningService {
    /// Derives Apple's SRP verifier exponent from PBKDF2 output: x = H(salt || H(":" || passwordKey)).
    static func srpVerifierExponent(salt: Data, passwordKey: Data) -> Data {
        let innerHash = Data(SHA256.hash(data: Data(":".utf8) + passwordKey))
        return Data(SHA256.hash(data: salt + innerHash))
    }

    static func inspectMainAppInfoPlist(inIPA archiveURL: URL) throws -> [String: Any] {
        let entries = try ZipArchiveService.readEntries(from: Data(contentsOf: archiveURL))
        guard let infoEntry = entries.first(where: { entry in
            let parts = entry.path.split(separator: "/")
            return parts.count == 3
                && parts[0] == "Payload"
                && parts[1].lowercased().hasSuffix(".app")
                && parts[2] == "Info.plist"
        }) else {
            throw KagiError.invalidInput("Unable to locate Payload/*.app/Info.plist in archive.")
        }
        guard let plist = try PropertyListSerialization.propertyList(
            from: infoEntry.data,
            format: nil
        ) as? [String: Any] else {
            throw KagiError.invalidInput("Unable to locate Payload/*.app/Info.plist in archive.")
        }
        return plist
    }

    static func httpRequest(
        url: URL,
        method: String,
        headers: [String: String] = [:],
        body: Data? = nil
    ) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 25
        request.httpBody = body
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        let config = URLSessionConfiguration.ephemeral
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard let httpResp = response as? HTTPURLResponse else {
            throw KagiError.unavailable("Invalid HTTP response from server.")
        }
        return (data, httpResp)
    }

    static func parseApplePlistOrJSON(_ data: Data) throws -> [String: Any] {
        try AnisetteGenerator.propertyList(from: data)
    }

    static func pbkdf2SHA256(password: Data, salt: Data, iterations: Int, keyLength: Int) throws -> Data {
        var derived = Data(count: keyLength)
        let status: Int32 = derived.withUnsafeMutableBytes { derivedBuf in
            password.withUnsafeBytes { passBuf in
                salt.withUnsafeBytes { saltBuf in
                    guard let outPtr = derivedBuf.bindMemory(to: UInt8.self).baseAddress,
                          let passPtr = passBuf.bindMemory(to: Int8.self).baseAddress,
                          let saltPtr = saltBuf.bindMemory(to: UInt8.self).baseAddress else {
                        return -1
                    }
                    return CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        passPtr,
                        password.count,
                        saltPtr,
                        salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                        UInt32(max(1, iterations)),
                        outPtr,
                        keyLength
                    )
                }
            }
        }
        guard status == kCCSuccess else {
            throw KagiError.unavailable("PBKDF2-SHA256 key derivation failed.")
        }
        return derived
    }

    static func aesCBCDecrypt(ciphertext: Data, key: Data, iv: Data) throws -> Data {
        var outLength = 0
        var buffer = Data(count: ciphertext.count + kCCBlockSizeAES128)
        let bufferCapacity = buffer.count
        let status: CCCryptorStatus = buffer.withUnsafeMutableBytes { outBuf in
            ciphertext.withUnsafeBytes { inBuf in
                key.withUnsafeBytes { keyBuf in
                    iv.withUnsafeBytes { ivBuf in
                        CCCrypt(
                            CCOperation(kCCDecrypt),
                            CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionPKCS7Padding),
                            keyBuf.baseAddress,
                            key.count,
                            ivBuf.baseAddress,
                            inBuf.baseAddress,
                            ciphertext.count,
                            outBuf.baseAddress,
                            bufferCapacity,
                            &outLength
                        )
                    }
                }
            }
        }
        guard status == kCCSuccess else {
            throw KagiError.unavailable("Failed to decrypt GrandSlam session payload.")
        }
        buffer.count = outLength
        return buffer
    }

    static func aesGCMTokenDecrypt(blob: Data, key: Data) throws -> Data {
        guard key.count == 32 else {
            throw KagiError.unavailable("GrandSlam app-token decryption requires a 32-byte active session key.")
        }
        let headerLength = 3
        let tagLength = 16
        guard blob.count >= headerLength + 12 + tagLength else {
            throw KagiError.unavailable("Encrypted GrandSlam app token is truncated.")
        }
        let aad = Data(blob.prefix(headerLength))
        guard aad == Data([0x00, 0x00, 0x01]) || aad == Data([0x00, 0x00, 0x02]) else {
            throw KagiError.unavailable("Encrypted GrandSlam app token has an unsupported envelope version.")
        }
        let tag = Data(blob.suffix(tagLength))
        let ciphertextEnd = blob.count - tagLength
        let symmetricKey = SymmetricKey(data: key)

        // Apple/Odysseus and SayoSign envelopes use a 16-byte nonce today; accept the
        // standard 12-byte GCM nonce as well for versioned envelopes from newer servers.
        var authenticationError: (any Error)?
        for nonceLength in [16, 12] {
            guard blob.count >= headerLength + nonceLength + tagLength else { continue }
            let nonceStart = headerLength
            let nonceEnd = nonceStart + nonceLength
            let nonceBytes = Data(blob[nonceStart..<nonceEnd])
            let ciphertext = Data(blob[nonceEnd..<ciphertextEnd])
            do {
                let nonce = try AES.GCM.Nonce(data: nonceBytes)
                let sealedBox = try AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag)
                return try AES.GCM.open(sealedBox, using: symmetricKey, authenticating: aad)
            } catch {
                authenticationError = error
            }
        }
        throw authenticationError ?? KagiError.unavailable("Encrypted GrandSlam app token is truncated.")
    }

    static func readBIOData(_ bio: OpaquePointer) -> Data {
        var ptr: UnsafeMutableRawPointer?
        let length = BIO_ctrl(bio, BIO_CTRL_INFO, 0, &ptr)
        guard length > 0, let validPtr = ptr else { return Data() }
        return Data(bytes: validPtr, count: Int(length))
    }

    static func bnToPaddedData(_ bn: OpaquePointer, length: Int) -> Data {
        let numBytes = Int((BN_num_bits(bn) + 7) / 8)
        var raw = Data(count: max(numBytes, 1))
        _ = raw.withUnsafeMutableBytes { buf -> Int32 in
            guard let base = buf.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return BN_bn2bin(bn, base)
        }
        raw.count = numBytes
        if raw.count >= length {
            return raw.suffix(length)
        }
        var padded = Data(repeating: 0, count: length - raw.count)
        padded.append(raw)
        return padded
    }

    static func dataToBN(_ data: Data) -> OpaquePointer? {
        data.withUnsafeBytes { buf in
            guard let base = buf.bindMemory(to: UInt8.self).baseAddress else { return nil }
            return BN_bin2bn(base, Int32(data.count), nil)
        }
    }
}
