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
}
