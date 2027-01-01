//
//  BackupEnvelope.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import CryptoKit
import Foundation

/// Versioned, authenticated container for a backup payload. The plaintext
/// never travels in the password-protected envelope; AES-GCM authenticates
/// both the contents and the KDF metadata before a restore can proceed.
public struct BackupEnvelope: Codable, Equatable, Sendable {
    public enum EnvelopeError: Error, Equatable {
        case unsupportedVersion(Int)
        case tampered
        case invalidPassword
        case invalidKDFParameters
    }

    /// Version 1 is the in-memory key API. Password-protected file backups
    /// use version 2 and include a random salt plus bounded PBKDF2 settings.
    public static let currentVersion = 1
    public static let passwordVersion = 2
    public static let passwordKDFIterations = 210_000
    private static let minimumKDFIterations = 100_000
    private static let maximumKDFIterations = 1_000_000
    private static let saltLength = 16
    private static let nonceLength = 12
    private static let authenticationTagLength = 16
    /// Bounds hostile passphrases before using them as an HMAC key.
    public static let maximumPasswordUTF8Bytes = 4_096

    public let version: Int
    public let nonce: Data
    public let sealed: Data
    public let salt: Data
    public let iterations: Int

    public init(
        version: Int, nonce: Data, sealed: Data,
        salt: Data = Data(), iterations: Int = 0
    ) {
        self.version = version
        self.nonce = nonce
        self.sealed = sealed
        self.salt = salt
        self.iterations = iterations
    }

    /// Seals `plaintext` under an already-derived key. Kept for callers
    /// that manage keys outside the backup-file workflow.
    public static func seal(
        _ plaintext: Data,
        using key: SymmetricKey
    ) throws -> BackupEnvelope {
        let box = try AES.GCM.seal(plaintext, using: key)
        guard let combined = box.combined else {
            throw EnvelopeError.tampered
        }
        return BackupEnvelope(
            version: currentVersion,
            nonce: box.nonce.withUnsafeBytes { Data($0) },
            sealed: combined)
    }

    /// Opens the key-based version-1 envelope.
    public func open(using key: SymmetricKey) throws -> Data {
        guard version == Self.currentVersion else {
            throw EnvelopeError.unsupportedVersion(version)
        }
        guard nonce.count == Self.nonceLength,
            sealed.count >= Self.nonceLength + Self.authenticationTagLength
        else {
            throw EnvelopeError.tampered
        }
        do {
            let box = try AES.GCM.SealedBox(combined: sealed)
            guard box.nonce.withUnsafeBytes({ Data($0) }) == nonce else {
                throw EnvelopeError.tampered
            }
            return try AES.GCM.open(box, using: key)
        } catch {
            throw EnvelopeError.tampered
        }
    }

    /// Encrypts a portable backup with a passphrase. The passphrase is
    /// never stored in the envelope; each file gets an independent salt.
    public static func seal(
        _ plaintext: Data,
        password: String
    ) throws -> BackupEnvelope {
        guard !password.isEmpty else { throw EnvelopeError.invalidPassword }
        guard password.utf8.count <= maximumPasswordUTF8Bytes else {
            throw EnvelopeError.invalidPassword
        }
        let saltKey = SymmetricKey(size: .bits128)
        let salt = saltKey.withUnsafeBytes { Data($0) }
        let rounds = passwordKDFIterations
        let key = try deriveKey(
            password: password, salt: salt,
            iterations: rounds)
        let authenticatedMetadata = metadata(
            version: passwordVersion,
            salt: salt,
            iterations: rounds)
        let box = try AES.GCM.seal(
            plaintext, using: key,
            authenticating: authenticatedMetadata)
        guard let combined = box.combined else {
            throw EnvelopeError.tampered
        }
        return BackupEnvelope(
            version: passwordVersion,
            nonce: box.nonce.withUnsafeBytes { Data($0) },
            sealed: combined,
            salt: salt,
            iterations: rounds)
    }

    /// Derives the password key with PBKDF2-HMAC-SHA256. Iterations are
    /// bounded both here and on decode to avoid attacker-controlled work.
    public static func deriveKey(
        password: String, salt: Data,
        iterations: Int
    ) throws -> SymmetricKey {
        guard !password.isEmpty else { throw EnvelopeError.invalidPassword }
        guard password.utf8.count <= maximumPasswordUTF8Bytes else {
            throw EnvelopeError.invalidPassword
        }
        guard salt.count == saltLength,
            (minimumKDFIterations...maximumKDFIterations).contains(iterations)
        else {
            throw EnvelopeError.invalidKDFParameters
        }
        let passwordData = Data(password.utf8)
        let hmacKey = SymmetricKey(data: passwordData)
        var u = Data(
            HMAC<CryptoKit.SHA256>.authenticationCode(
                for: salt + Data([0, 0, 0, 1]), using: hmacKey))
        var accumulator = [UInt8](u)
        guard accumulator.count == 32 else {
            throw EnvelopeError.invalidKDFParameters
        }
        if iterations > 1 {
            for _ in 1..<iterations {
                u = Data(HMAC<CryptoKit.SHA256>.authenticationCode(for: u, using: hmacKey))
                for index in accumulator.indices {
                    accumulator[index] ^= u[index]
                }
            }
        }
        let derived = SymmetricKey(data: Data(accumulator))
        accumulator.withUnsafeMutableBytes { bytes in
            bytes.initializeMemory(as: UInt8.self, repeating: 0)
        }
        return derived
    }

    /// Opens a version-2 password envelope. A wrong passphrase, changed
    /// ciphertext, salt, nonce, or work factor is reported as tampering.
    public func open(password: String) throws -> Data {
        guard version == Self.passwordVersion else {
            throw EnvelopeError.unsupportedVersion(version)
        }
        guard !password.isEmpty else { throw EnvelopeError.invalidPassword }
        guard password.utf8.count <= Self.maximumPasswordUTF8Bytes else {
            throw EnvelopeError.invalidPassword
        }
        guard nonce.count == Self.nonceLength,
            sealed.count >= Self.nonceLength + Self.authenticationTagLength,
            salt.count == Self.saltLength,
            (Self.minimumKDFIterations...Self.maximumKDFIterations)
                .contains(iterations)
        else {
            throw EnvelopeError.invalidKDFParameters
        }
        let key = try Self.deriveKey(
            password: password, salt: salt,
            iterations: iterations)
        do {
            let box = try AES.GCM.SealedBox(combined: sealed)
            guard box.nonce.withUnsafeBytes({ Data($0) }) == nonce else {
                throw EnvelopeError.tampered
            }
            return try AES.GCM.open(
                box,
                using: key,
                authenticating: Self.metadata(
                    version: version,
                    salt: salt,
                    iterations: iterations))
        } catch let error as EnvelopeError {
            throw error
        } catch {
            throw EnvelopeError.tampered
        }
    }

    private static func metadata(
        version: Int, salt: Data,
        iterations: Int
    ) -> Data {
        var data = Data("KagiStore encrypted backup".utf8)
        data.append(0)
        var encodedVersion = UInt32(version).bigEndian
        var encodedIterations = UInt32(iterations).bigEndian
        withUnsafeBytes(of: &encodedVersion) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: &encodedIterations) { data.append(contentsOf: $0) }
        data.append(salt)
        return data
    }

    private enum CodingKeys: String, CodingKey {
        case version, nonce, sealed, salt, iterations
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        nonce = try container.decode(Data.self, forKey: .nonce)
        sealed = try container.decode(Data.self, forKey: .sealed)
        salt = try container.decodeIfPresent(Data.self, forKey: .salt) ?? Data()
        iterations = try container.decodeIfPresent(Int.self, forKey: .iterations) ?? 0
    }
}
