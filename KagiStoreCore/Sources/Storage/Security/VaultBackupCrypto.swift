// Copyright (c) KagiStore. All rights reserved.

import CommonCrypto
import CryptoKit
import Foundation

/// Parsed backup container: manifest bytes plus the sealed payload.
struct ParsedVaultBackup: Sendable {
    let manifest: Data
    let ciphertext: Data
}

/// Key derivation and AES-GCM sealing shared by backup export and restore.
enum VaultBackupCrypto {
    enum CryptoError: Error, Equatable {
        case invalidBackup
        case keyDerivationFailed
        case unsealFailed
    }

    /// Derives a 256-bit key from a user passphrase with PBKDF2-HMAC-SHA256.
    static func deriveKey(passphrase: String, salt: Data, iterations: UInt32) throws -> SymmetricKey {
        let passData = Data(passphrase.utf8)
        var derived = Data(count: 32)
        let status: Int32 = derived.withUnsafeMutableBytes { derivedBuffer in
            passData.withUnsafeBytes { passBuffer in
                salt.withUnsafeBytes { saltBuffer in
                    guard let derivedBase = derivedBuffer.bindMemory(to: UInt8.self).baseAddress,
                          let passBase = passBuffer.bindMemory(to: Int8.self).baseAddress,
                          let saltBase = saltBuffer.bindMemory(to: UInt8.self).baseAddress else {
                        return Int32(kCCParamError)
                    }
                    return CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        passBase,
                        passData.count,
                        saltBase,
                        salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                        iterations,
                        derivedBase,
                        32
                    )
                }
            }
        }
        guard status == kCCSuccess else { throw CryptoError.keyDerivationFailed }
        return SymmetricKey(data: derived)
    }

    static func seal(_ plaintext: Data, key: SymmetricKey, associatedData: Data) throws -> Data {
        let box = try AES.GCM.seal(plaintext, using: key, authenticating: associatedData)
        // SAFETY: AES.GCM.SealedBox guarantees nonce, ciphertext, and tag are present after sealing.
        return box.combined ?? Data()
    }

    static func open(_ sealed: Data, key: SymmetricKey, associatedData: Data) throws -> Data {
        guard let box = try? AES.GCM.SealedBox(combined: sealed) else { throw CryptoError.unsealFailed }
        guard let opened = try? AES.GCM.open(box, using: key, authenticating: associatedData) else {
            throw CryptoError.unsealFailed
        }
        return opened
    }

    static func randomBytes(count: Int) throws -> Data {
        guard count > 0 else { throw CryptoError.invalidBackup }
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        guard status == errSecSuccess else { throw CryptoError.invalidBackup }
        return Data(bytes)
    }

    /// Splits `magic || big-endian manifest length || manifest || ciphertext`.
    static func parse(_ data: Data, expectedMagic: String) throws -> ParsedVaultBackup? {
        let magicBytes = Data(expectedMagic.utf8)
        guard data.count > magicBytes.count + 4 else { return nil }
        guard data.prefix(magicBytes.count) == magicBytes else { return nil }
        let lengthStart = data.startIndex + magicBytes.count
        let lengthEnd = lengthStart + 4
        let lengthData = Data(data[lengthStart..<lengthEnd])
        let manifestLength = (Int(lengthData[lengthData.startIndex]) << 24)
            | (Int(lengthData[lengthData.startIndex + 1]) << 16)
            | (Int(lengthData[lengthData.startIndex + 2]) << 8)
            | Int(lengthData[lengthData.startIndex + 3])
        guard manifestLength > 0, data.count > lengthEnd - data.startIndex + manifestLength else { return nil }
        let manifest = data[lengthEnd..<(lengthEnd + manifestLength)]
        let ciphertext = data[(lengthEnd + manifestLength)...]
        guard !ciphertext.isEmpty else { return nil }
        return ParsedVaultBackup(manifest: Data(manifest), ciphertext: Data(ciphertext))
    }
}
