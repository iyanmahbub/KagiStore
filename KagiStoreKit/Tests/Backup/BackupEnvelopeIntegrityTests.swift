//
//  BackupEnvelopeIntegrityTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import CryptoKit
import XCTest
@testable import KagiStoreKit

final class BackupEnvelopeIntegrityTests: XCTestCase {
    func testPasswordEnvelopeRejectsMalformedNonceBeforeOpening() throws {
        let valid = try BackupEnvelope.seal(
            Data("payload".utf8), password: "a sufficiently long passphrase")
        let malformed = BackupEnvelope(
            version: valid.version,
            nonce: Data([0x01]),
            sealed: valid.sealed,
            salt: valid.salt,
            iterations: valid.iterations)
        XCTAssertThrowsError(
            try malformed.open(password: "a sufficiently long passphrase")
        ) { error in
            XCTAssertEqual(error as? BackupEnvelope.EnvelopeError, .tampered)
        }
    }

    func testPasswordEnvelopeRejectsTruncatedAuthenticatedCiphertext() throws {
        let valid = try BackupEnvelope.seal(
            Data("payload".utf8), password: "a sufficiently long passphrase")
        let malformed = BackupEnvelope(
            version: valid.version,
            nonce: valid.nonce,
            sealed: Data(repeating: 0, count: 27),
            salt: valid.salt,
            iterations: valid.iterations)
        XCTAssertThrowsError(
            try malformed.open(password: "a sufficiently long passphrase")
        ) { error in
            XCTAssertEqual(error as? BackupEnvelope.EnvelopeError, .tampered)
        }
    }

    func testPasswordEnvelopeRejectsOversizedPassphraseOnSealAndOpen() throws {
        let oversized = String(
            repeating: "x",
            count: BackupEnvelope.maximumPasswordUTF8Bytes + 1)
        XCTAssertThrowsError(
            try BackupEnvelope.seal(Data("payload".utf8), password: oversized)
        ) { error in
            XCTAssertEqual(error as? BackupEnvelope.EnvelopeError, .invalidPassword)
        }

        let valid = try BackupEnvelope.seal(
            Data("payload".utf8), password: "a sufficiently long passphrase")
        XCTAssertThrowsError(try valid.open(password: oversized)) { error in
            XCTAssertEqual(error as? BackupEnvelope.EnvelopeError, .invalidPassword)
        }
    }

    func testKeyEnvelopeRejectsMalformedNonceBeforeOpening() throws {
        let key = SymmetricKey(size: .bits256)
        let valid = try BackupEnvelope.seal(Data("payload".utf8), using: key)
        let malformed = BackupEnvelope(
            version: valid.version,
            nonce: Data([0x01]),
            sealed: valid.sealed)
        XCTAssertThrowsError(try malformed.open(using: key)) { error in
            XCTAssertEqual(error as? BackupEnvelope.EnvelopeError, .tampered)
        }
    }

    func testPasswordEnvelopeRoundTripStillWorks() throws {
        let plaintext = Data("authenticated backup payload".utf8)
        let envelope = try BackupEnvelope.seal(
            plaintext, password: "correct horse battery staple")
        XCTAssertEqual(
            try envelope.open(password: "correct horse battery staple"),
            plaintext)
    }
}
