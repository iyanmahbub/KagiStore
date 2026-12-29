//
//  KagiVaultArchiveTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest

@testable import KagiStoreKit

/// The `.kagivault` container: it opens with the right passphrase, nothing else
/// opens it, and a wrong passphrase is never mistaken for damage.
final class KagiVaultArchiveTests: XCTestCase {
    private func payload() throws -> KagiVaultArchive.Payload {
        let bundle = try BackupBundle.encode(
            BackupBundle.Contents(
                sourcesJSON: Data(#"[{"feedURL":"https://example.com/feed.json"}]"#.utf8),
                settingsJSON: Data(#"{"signingMode":"automatic"}"#.utf8),
                certificates: [
                    BackupBundle.SavedCertificate(
                        label: "Example", p12: Data([0x30, 0x01]), password: "secret")
                ]))
        return KagiVaultArchive.Payload(
            backupBundle: bundle,
            pairingRecords: [
                KagiVaultArchive.PairingEntry(
                    label: "device.mobiledevicepairing",
                    data: Data("pairing-bytes".utf8))
            ],
            preferences: KagiVaultArchive.Preferences(
                visualTheme: "dark",
                fontFamily: "rounded",
                fontScale: 1.1,
                animationsEnabled: false,
                userTintHex: "#4A5CF2",
                configurationJSON: Data(#"{"signingMode":"automatic"}"#.utf8)))
    }

    func testRoundTripRestoresEveryPart() throws {
        let original = try payload()
        let sealed = try KagiVaultArchive.seal(original, password: "correct horse battery")
        let restored = try KagiVaultArchive.open(sealed, password: "correct horse battery")

        XCTAssertEqual(restored.backupBundle, original.backupBundle)
        XCTAssertEqual(restored.pairingRecords, original.pairingRecords)
        XCTAssertEqual(restored.preferences, original.preferences)
        // The bundle inside is still the readable zip the rest of the app knows.
        let contents = try BackupBundle.decode(restored.backupBundle)
        XCTAssertEqual(contents.certificates.count, 1)
        XCTAssertEqual(contents.certificates.first?.label, "Example")
    }

    func testWrongPasswordIsRejected() throws {
        let sealed = try KagiVaultArchive.seal(try payload(), password: "right")
        XCTAssertThrowsError(try KagiVaultArchive.open(sealed, password: "wrong")) { error in
            XCTAssertEqual(error as? KagiVaultArchive.VaultError, .wrongPassword)
        }
        XCTAssertThrowsError(try KagiVaultArchive.open(sealed, password: "")) { error in
            XCTAssertEqual(error as? KagiVaultArchive.VaultError, .wrongPassword)
        }
    }

    func testTamperedCiphertextIsRejected() throws {
        var sealed = try KagiVaultArchive.seal(try payload(), password: "right")
        // Flip a byte inside the base64 ciphertext region, past the header.
        let index = sealed.count - 40
        sealed[index] = sealed[index] == UInt8(ascii: "A") ? UInt8(ascii: "B") : UInt8(ascii: "A")
        XCTAssertThrowsError(try KagiVaultArchive.open(sealed, password: "right"))
    }

    func testAnotherVaultsPassphraseDoesNotOpenThisOne() throws {
        let first = try KagiVaultArchive.seal(try payload(), password: "first")
        let second = try KagiVaultArchive.seal(try payload(), password: "second")
        XCTAssertNoThrow(try KagiVaultArchive.open(first, password: "first"))
        XCTAssertThrowsError(try KagiVaultArchive.open(second, password: "first")) { error in
            XCTAssertEqual(error as? KagiVaultArchive.VaultError, .wrongPassword)
        }
        // Independent salt per file: identical payloads must not share bytes.
        XCTAssertNotEqual(first, second)
    }

    func testNotAVaultIsRefusedBeforeAnythingIsDecrypted() throws {
        XCTAssertFalse(KagiVaultArchive.isVault(Data("hello".utf8)))
        XCTAssertThrowsError(
            try KagiVaultArchive.open(Data("hello".utf8), password: "anything")
        ) { error in
            XCTAssertEqual(error as? KagiVaultArchive.VaultError, .notAVault)
        }
        let sealed = try KagiVaultArchive.seal(try payload(), password: "right")
        XCTAssertTrue(KagiVaultArchive.isVault(sealed))
    }

    func testAnEmptyVaultIsRefused() throws {
        XCTAssertThrowsError(
            try KagiVaultArchive.seal(KagiVaultArchive.Payload(), password: "right")
        ) { error in
            XCTAssertEqual(error as? KagiVaultArchive.VaultError, .emptyVault)
        }
    }

    func testTheFileNameSaysWhatItIs() {
        let name = KagiVaultArchive.suggestedFileName(
            for: Date(timeIntervalSince1970: 1_790_000_000))
        XCTAssertTrue(name.hasSuffix(".kagivault"))
        XCTAssertTrue(name.hasPrefix("KagiStore-"))
        XCTAssertFalse(name.contains(":"))
    }
}
