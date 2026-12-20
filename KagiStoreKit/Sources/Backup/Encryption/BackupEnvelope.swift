import Foundation
import CryptoKit

/// Versioned, authenticated container for a backup payload. The
/// plaintext never travels in the envelope; AES-GCM provides
/// confidentiality and detects tampering on open.
public struct BackupEnvelope: Codable, Equatable, Sendable {
    public enum EnvelopeError: Error, Equatable {
        case unsupportedVersion(Int)
        case tampered
    }

    public static let currentVersion = 1

    public let version: Int
    public let nonce: Data
    public let sealed: Data

    public init(version: Int, nonce: Data, sealed: Data) {
        self.version = version
        self.nonce = nonce
        self.sealed = sealed
    }

    /// Seals `plaintext` under `key`.
    public static func seal(_ plaintext: Data,
                            using key: SymmetricKey) throws -> BackupEnvelope {
        let box = try AES.GCM.seal(plaintext, using: key)
        guard let combined = box.combined else {
            throw EnvelopeError.tampered
        }
        return BackupEnvelope(version: currentVersion,
                              nonce: box.nonce.withUnsafeBytes { Data($0) },
                              sealed: combined)
    }

    /// Opens the envelope, verifying authenticity. Wrong keys and
    /// edited bytes both fail here.
    public func open(using key: SymmetricKey) throws -> Data {
        guard version == Self.currentVersion else {
            throw EnvelopeError.unsupportedVersion(version)
        }
        let box = try AES.GCM.SealedBox(combined: sealed)
        do {
            return try AES.GCM.open(box, using: key)
        } catch {
            throw EnvelopeError.tampered
        }
    }
}
