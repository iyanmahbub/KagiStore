import XCTest
import CryptoKit
@testable import KagiStoreKit

/// Envelope seal/open round trip and tamper detection.
final class BackupEncryptionTests: XCTestCase {
    private let key = SymmetricKey(size: .bits256)

    func testSealAndOpenRoundTrip() throws {
        let plaintext = Data("backup contents".utf8)
        let envelope = try BackupEnvelope.seal(plaintext, using: key)
        XCTAssertEqual(envelope.version, BackupEnvelope.currentVersion)
        XCTAssertEqual(try envelope.open(using: key), plaintext)
    }

    func testTamperedEnvelopeFailsOpen() throws {
        let envelope = try BackupEnvelope.seal(Data("x".utf8), using: key)
        var bytes = envelope.sealed
        bytes[bytes.count - 1] ^= 0xFF
        let tampered = BackupEnvelope(version: envelope.version,
                                      nonce: envelope.nonce,
                                      sealed: bytes)
        XCTAssertThrowsError(try tampered.open(using: key)) { error in
            XCTAssertEqual(error as? BackupEnvelope.EnvelopeError,
                           .tampered)
        }
    }

    func testWrongKeyFailsOpen() throws {
        let envelope = try BackupEnvelope.seal(Data("x".utf8), using: key)
        let otherKey = SymmetricKey(size: .bits256)
        XCTAssertThrowsError(try envelope.open(using: otherKey))
    }

    func testPasswordProtectedEnvelopeRoundTripsAndDoesNotPersistPassword() throws {
        let plaintext = Data("certificates and settings".utf8)
        let envelope = try BackupEnvelope.seal(plaintext,
                                               password: "correct horse battery staple")
        XCTAssertEqual(envelope.version, BackupEnvelope.passwordVersion)
        XCTAssertEqual(envelope.iterations, BackupEnvelope.passwordKDFIterations)
        XCTAssertEqual(envelope.salt.count, 16)
        XCTAssertEqual(try envelope.open(password: "correct horse battery staple"),
                       plaintext)
        let encoded = try JSONEncoder().encode(envelope)
        XCTAssertNil(String(data: encoded, encoding: .utf8)?.range(of: "correct horse battery staple"))
    }

    func testPasswordProtectedEnvelopeRejectsWrongPasswordAndTamperedMetadata() throws {
        let envelope = try BackupEnvelope.seal(Data("sensitive".utf8),
                                               password: "a sufficiently long passphrase")
        XCTAssertThrowsError(try envelope.open(password: "wrong passphrase")) { error in
            XCTAssertEqual(error as? BackupEnvelope.EnvelopeError, .tampered)
        }
        let changed = BackupEnvelope(version: envelope.version,
                                     nonce: envelope.nonce,
                                     sealed: envelope.sealed,
                                     salt: Data(repeating: 0, count: 16),
                                     iterations: envelope.iterations)
        XCTAssertThrowsError(try changed.open(password: "a sufficiently long passphrase")) { error in
            XCTAssertEqual(error as? BackupEnvelope.EnvelopeError, .tampered)
        }
    }

    func testPBKDF2UsesHMACSHA256() throws {
        let salt = Data((0..<16).map(UInt8.init))
        let derived = try BackupEnvelope.deriveKey(
            password: "correct horse battery staple",
            salt: salt,
            iterations: 100_000)
        let bytes = derived.withUnsafeBytes { Data($0) }
        XCTAssertEqual(bytes.map { String(format: "%02x", $0) }.joined(),
                       "49d49c25f597846209f0d92e7770ab64e1c75e94b4ce6c509265ee67175d2a1e")
    }

    func testPasswordKDFRejectsUnboundedWorkFactors() {
        XCTAssertThrowsError(try BackupEnvelope.deriveKey(
            password: "password", salt: Data(repeating: 0, count: 16),
            iterations: 1)) { error in
                XCTAssertEqual(error as? BackupEnvelope.EnvelopeError,
                               .invalidKDFParameters)
            }
    }
}
