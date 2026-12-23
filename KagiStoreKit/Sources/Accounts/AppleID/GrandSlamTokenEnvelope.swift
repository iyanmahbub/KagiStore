//
//  GrandSlamTokenEnvelope.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import CryptoKit
import Foundation

/// Why an encrypted GrandSlam app-token blob could not be opened. Every case names the check that
/// failed, so a rejected sign-in reports the real cause instead of one generic message.
enum GrandSlamTokenDecryptionError: Error, Equatable, Sendable {
    case invalidKeyLength(Int)
    case truncated(byteCount: Int)
    case authenticationFailed(header: String, byteCount: Int)

    /// Plain, secret-free explanation for diagnostics and for the surfaced error.
    var reason: String {
        switch self {
        case .invalidKeyLength(let count):
            "the session key is \(count) bytes instead of 32"
        case .truncated(let byteCount):
            "the encrypted token is only \(byteCount) bytes"
        case .authenticationFailed(let header, let byteCount):
            "the encrypted token failed authentication (envelope header \(header), \(byteCount) bytes)"
        }
    }

    /// `true` when the key or blob is structurally unusable, `false` for a well-formed blob that
    /// does not belong to the active session.
    var isParameterFailure: Bool {
        switch self {
        case .invalidKeyLength, .truncated: true
        case .authenticationFailed: false
        }
    }
}

extension GrandSlamTokenDecryptionError: LocalizedError {
    var errorDescription: String? {
        "The encrypted GrandSlam app token could not be opened: \(reason)."
    }
}

/// Apple's encrypted app-token blob: `header (3 bytes) | nonce (16) | ciphertext | GCM tag (16)`.
///
/// Apple's responses start with the ASCII header `XYZ`. The header is authenticated as additional
/// data and never interpreted: the GCM tag alone proves that the blob was produced for this
/// session key, so no particular header value is required or refused up front.
struct GrandSlamTokenEnvelope: Sendable {
    static let headerLength = 3
    static let tagLength = 16
    static let sessionKeyLength = 32
    /// Apple sends a 16-byte nonce; the standard 12-byte GCM nonce is tried second.
    static let nonceLengths = [16, 12]
    /// Header, a full-size nonce, at least one ciphertext byte and the tag.
    static let minimumLength = headerLength + 16 + 1 + tagLength

    private let blob: Data

    init(blob: Data) {
        self.blob = Data(blob)
    }

    /// The header bytes as lowercase hex, for example `58 59 5a`.
    var headerDescription: String {
        blob.prefix(Self.headerLength).map { String(format: "%02x", $0) }.joined(separator: " ")
    }

    /// Authenticates and decrypts the blob with the session's `sk`.
    func open(using key: Data) throws -> Data {
        guard key.count == Self.sessionKeyLength else {
            throw GrandSlamTokenDecryptionError.invalidKeyLength(key.count)
        }
        guard blob.count >= Self.minimumLength else {
            throw GrandSlamTokenDecryptionError.truncated(byteCount: blob.count)
        }
        let header = Data(blob.prefix(Self.headerLength))
        let tag = Data(blob.suffix(Self.tagLength))
        let ciphertextEnd = blob.count - Self.tagLength
        let symmetricKey = SymmetricKey(data: key)
        for nonceLength in Self.nonceLengths {
            let nonceEnd = Self.headerLength + nonceLength
            do {
                let nonce = try AES.GCM.Nonce(data: Data(blob[Self.headerLength..<nonceEnd]))
                let sealedBox = try AES.GCM.SealedBox(
                    nonce: nonce,
                    ciphertext: Data(blob[nonceEnd..<ciphertextEnd]),
                    tag: tag
                )
                return try AES.GCM.open(sealedBox, using: symmetricKey, authenticating: header)
            } catch {
                continue
            }
        }
        throw GrandSlamTokenDecryptionError.authenticationFailed(
            header: headerDescription,
            byteCount: blob.count
        )
    }
}
