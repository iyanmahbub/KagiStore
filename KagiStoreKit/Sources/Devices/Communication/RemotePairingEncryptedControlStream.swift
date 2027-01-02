//
//  RemotePairingEncryptedControlStream.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import CryptoKit
import Foundation

/// Host-side RPPairing post-verify AEAD codec for the raw JSON socket profile.
/// It handles cryptographic records only; callers wrap ciphertext in the
/// protocol's streamEncrypted envelope and keep transport sequence numbers separate.
public final class RemotePairingEncryptedControlStream: @unchecked Sendable {
    public enum StreamError: Error, Equatable, Sendable {
        case invalidSharedSecret, streamClosed, requestInProgress, messageTooLarge
        case truncatedCiphertext, authenticationFailed, counterExhausted
    }

    public static let authenticationTagByteCount = 16
    public static let maximumPlaintextByteCount = 60_000

    private let lock = NSLock()
    private var clientKey: SymmetricKey?
    private var serverKey: SymmetricKey?
    private var encryptedSequence: UInt64 = 0
    private var awaitingResponse = false
    private var isClosed = false

    /// Must receive the X25519 secret only after Pair-Verify state 4 succeeds.
    public init(authenticatedSharedSecret: Data) throws {
        guard authenticatedSharedSecret.count == 32 else {
            throw StreamError.invalidSharedSecret
        }
        let input = SymmetricKey(data: authenticatedSharedSecret)
        clientKey = HKDF<SHA512>.deriveKey(
            inputKeyMaterial: input, salt: Data(),
            info: Data("ClientEncrypt-main".utf8), outputByteCount: 32)
        serverKey = HKDF<SHA512>.deriveKey(
            inputKeyMaterial: input, salt: Data(),
            info: Data("ServerEncrypt-main".utf8), outputByteCount: 32)
    }

    /// Shared request/response sequence. It advances only after the matching
    /// device response authenticates successfully.
    public var encryptedSequenceNumber: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return encryptedSequence
    }

    public var hasOutstandingRequest: Bool {
        lock.lock()
        defer { lock.unlock() }
        return awaitingResponse
    }

    /// Returns ciphertext followed by the 16-byte Poly1305 tag.
    public func seal(_ plaintext: Data) throws -> Data {
        lock.lock()
        defer { lock.unlock() }
        guard !isClosed, let clientKey else { throw StreamError.streamClosed }
        guard !awaitingResponse else { throw StreamError.requestInProgress }
        guard plaintext.count <= Self.maximumPlaintextByteCount else {
            throw StreamError.messageTooLarge
        }
        guard encryptedSequence < UInt64.max else {
            closeLocked()
            throw StreamError.counterExhausted
        }
        do {
            let box = try ChaChaPoly.seal(
                plaintext, using: clientKey, nonce: try Self.nonce(for: encryptedSequence))
            let result = box.ciphertext + box.tag
            awaitingResponse = true
            return result
        } catch {
            closeLocked()
            throw StreamError.authenticationFailed
        }
    }

    /// Opens exactly the next device-to-host record. Any invalid record closes
    /// the codec, preventing replay or continuation after counter desynchronisation.
    public func open(_ ciphertextAndTag: Data) throws -> Data {
        lock.lock()
        defer { lock.unlock() }
        guard !isClosed, let serverKey, awaitingResponse else { throw StreamError.streamClosed }
        guard ciphertextAndTag.count >= Self.authenticationTagByteCount else {
            closeLocked()
            throw StreamError.truncatedCiphertext
        }
        guard
            ciphertextAndTag.count
                <= Self.maximumPlaintextByteCount + Self.authenticationTagByteCount
        else {
            closeLocked()
            throw StreamError.messageTooLarge
        }
        guard encryptedSequence < UInt64.max else {
            closeLocked()
            throw StreamError.counterExhausted
        }
        do {
            let box = try ChaChaPoly.SealedBox(
                nonce: try Self.nonce(for: encryptedSequence),
                ciphertext: Data(ciphertextAndTag.dropLast(Self.authenticationTagByteCount)),
                tag: Data(ciphertextAndTag.suffix(Self.authenticationTagByteCount)))
            let plaintext = try ChaChaPoly.open(box, using: serverKey)
            encryptedSequence += 1
            awaitingResponse = false
            return plaintext
        } catch {
            closeLocked()
            throw StreamError.authenticationFailed
        }
    }

    public func close() {
        lock.lock()
        defer { lock.unlock() }
        closeLocked()
    }

    private func closeLocked() {
        clientKey = nil
        serverKey = nil
        encryptedSequence = 0
        awaitingResponse = false
        isClosed = true
    }

    /// Raw RPPairing socket nonce: UInt64 little-endian counter + four zero bytes.
    private static func nonce(for counter: UInt64) throws -> ChaChaPoly.Nonce {
        var value = counter.littleEndian
        let bytes =
            withUnsafeBytes(of: &value) { Data($0) }
            + Data(repeating: 0, count: 4)
        return try ChaChaPoly.Nonce(data: bytes)
    }
}
