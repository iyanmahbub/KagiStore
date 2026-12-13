// Copyright (c) KagiStore. All rights reserved.

import CryptoKit
import Foundation

/// Decodes plaintext, base64-wrapped, and authenticated AES-GCM source payloads.
///
/// Encrypted feeds use a JSON envelope with `algorithm`, `nonce`, `ciphertext`, and `tag` fields.
/// The AES key is supplied separately by the caller and is never read from the feed itself.
public struct EncryptedSourceDecoder: Sendable {
    public enum DecodeError: LocalizedError, Equatable {
        case payloadTooLarge
        case invalidEnvelope
        case invalidBase64
        case unsupportedAlgorithm(String)
        case missingKey
        case invalidKey
        case authenticationFailed
        case excessiveNesting

        public var errorDescription: String? {
            switch self {
            case .payloadTooLarge: "The source feed exceeds the configured size limit."
            case .invalidEnvelope: "The encrypted source envelope is incomplete or malformed."
            case .invalidBase64: "The source feed contains invalid base64 data."
            case .unsupportedAlgorithm(let name): "The source feed uses an unsupported cipher: \(name)."
            case .missingKey: "This source is encrypted. Provide its AES-GCM key to decode it."
            case .invalidKey: "The AES-GCM key must contain 16, 24, or 32 bytes."
            case .authenticationFailed: "The source could not be authenticated with this key."
            case .excessiveNesting: "The source contains too many nested encoding layers."
            }
        }
    }

    private static let maximumNesting = 3
    private let maximumPayloadSize: Int

    /// Creates a decoder with a bounded plaintext size. The upper limit is capped at 64 MiB.
    public init(maximumPayloadSize: Int = 24 * 1_024 * 1_024) {
        self.maximumPayloadSize = min(max(1, maximumPayloadSize), 64 * 1_024 * 1_024)
    }

    /// Returns JSON bytes for a supported feed, preserving already-plaintext JSON unchanged.
    public func decode(_ data: Data, key: Data? = nil) throws -> Data {
        guard data.count <= encodedPayloadLimit else { throw DecodeError.payloadTooLarge }
        return try decode(data, key: key, depth: 0)
    }

    private var encodedPayloadLimit: Int {
        maximumPayloadSize + maximumPayloadSize / 2
    }

    private func decode(_ data: Data, key: Data?, depth: Int) throws -> Data {
        guard depth <= Self.maximumNesting else { throw DecodeError.excessiveNesting }
        guard data.count <= encodedPayloadLimit else { throw DecodeError.payloadTooLarge }

        if let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
           let dictionary = object as? [String: Any],
           let decoded = try decodeDictionary(dictionary, key: key, depth: depth) {
            return decoded
        }
        if let decoded = try decodeBase64JSON(data, key: key, depth: depth) {
            return decoded
        }
        guard data.count <= maximumPayloadSize else { throw DecodeError.payloadTooLarge }
        return data
    }

    private func decodeDictionary(_ object: [String: Any], key: Data?, depth: Int) throws -> Data? {
        if let envelope = encryptedEnvelope(in: object) {
            let plaintext = try decrypt(envelope, key: key)
            guard plaintext.count <= maximumPayloadSize else { throw DecodeError.payloadTooLarge }
            return try decode(plaintext, key: key, depth: depth + 1)
        }
        guard let encoded = base64Payload(in: object) else { return nil }
        let decoded = try decodeBase64(encoded)
        guard decoded.count <= maximumPayloadSize else { throw DecodeError.payloadTooLarge }
        return try decode(decoded, key: key, depth: depth + 1)
    }

    private func decodeBase64JSON(_ data: Data, key: Data?, depth: Int) throws -> Data? {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let decoded = try? decodeBase64(trimmed), isJSONPayload(decoded) else { return nil }
        guard decoded.count <= maximumPayloadSize else { throw DecodeError.payloadTooLarge }
        return try decode(decoded, key: key, depth: depth + 1)
    }

    private func encryptedEnvelope(in object: [String: Any]) -> [String: Any]? {
        if let namespaced = object["_kagiEncrypted"] as? [String: Any] { return namespaced }
        if let encryption = object["encryption"] as? [String: Any] { return encryption }
        if object["encrypted"] as? Bool == true { return object }
        let hasCiphertext = object["ciphertext"] != nil || object["combined"] != nil || object["sealedData"] != nil
        return object["algorithm"] != nil && hasCiphertext ? object : nil
    }

    private func base64Payload(in object: [String: Any]) -> String? {
        let encoding = (object["encoding"] as? String ?? object["format"] as? String ?? "")
            .lowercased()
        guard ["base64", "base64-json", "base64+json"].contains(encoding) else { return nil }
        return object["payload"] as? String ?? object["data"] as? String
    }

    private func decrypt(_ envelope: [String: Any], key: Data?) throws -> Data {
        let algorithm = (envelope["algorithm"] as? String ?? envelope["cipher"] as? String ?? "AES-GCM")
            .uppercased()
            .replacingOccurrences(of: "_", with: "-")
        guard ["AES-GCM", "AES-128-GCM", "AES-192-GCM", "AES-256-GCM"].contains(algorithm) else {
            throw DecodeError.unsupportedAlgorithm(algorithm)
        }
        guard let key else { throw DecodeError.missingKey }
        guard [16, 24, 32].contains(key.count) else { throw DecodeError.invalidKey }

        if let combined = envelope["combined"] as? String ?? envelope["sealedData"] as? String {
            let encoded = try decodeBase64(combined)
            guard let box = try? AES.GCM.SealedBox(combined: encoded),
                  let plaintext = try? AES.GCM.open(box, using: SymmetricKey(data: key)) else {
                throw DecodeError.authenticationFailed
            }
            return plaintext
        }

        guard let nonceText = envelope["nonce"] as? String,
              let ciphertextText = envelope["ciphertext"] as? String ?? envelope["payload"] as? String,
              let tagText = envelope["tag"] as? String else {
            throw DecodeError.invalidEnvelope
        }
        let nonceData = try decodeBase64(nonceText)
        let ciphertext = try decodeBase64(ciphertextText)
        let tag = try decodeBase64(tagText)
        guard let nonce = try? AES.GCM.Nonce(data: nonceData),
              let box = try? AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag) else {
            throw DecodeError.invalidEnvelope
        }
        let associatedData: Data?
        if let encodedData = envelope["authenticatedData"] as? String {
            associatedData = try decodeBase64(encodedData)
        } else {
            associatedData = nil
        }
        guard let plaintext = try? AES.GCM.open(
            box,
            using: SymmetricKey(data: key),
            authenticating: associatedData ?? Data()
        ) else {
            throw DecodeError.authenticationFailed
        }
        return plaintext
    }

    private func decodeBase64(_ value: String) throws -> Data {
        guard let decoded = Data(base64Encoded: value, options: [.ignoreUnknownCharacters]) else {
            throw DecodeError.invalidBase64
        }
        return decoded
    }

    private func isJSONPayload(_ data: Data) -> Bool {
        guard let first = data.first else { return false }
        return first == 0x7B || first == 0x5B
    }
}
