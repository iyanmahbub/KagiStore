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

    func testPortableTweakVaultArchiveIsSealedAndRestored() throws {
        let tweakArchive = Data("portable tweak manifest and payload bytes".utf8)
        let payload = KagiVaultArchive.Payload(
            tweakVaultArchive: tweakArchive)
        let sealed = try KagiVaultArchive.seal(payload, password: "long enough passphrase")
        let restored = try KagiVaultArchive.open(sealed, password: "long enough passphrase")

        XCTAssertEqual(restored.tweakVaultArchive, tweakArchive)
        XCTAssertTrue(restored.backupBundle.isEmpty)
        XCTAssertTrue(restored.pairingRecords.isEmpty)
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

    func testDuplicatePairingLabelsAreRejected() throws {
        let duplicate = KagiVaultArchive.Payload(pairingRecords: [
            .init(label: "Phone.mobiledevicepairing", data: Data("one".utf8)),
            .init(label: "phone.mobiledevicepairing", data: Data("two".utf8)),
        ])
        XCTAssertThrowsError(try KagiVaultArchive.seal(duplicate, password: "passphrase"))
    }

    func testPairingRecordCountAndSizeAreBounded() throws {
        let tooMany = KagiVaultArchive.Payload(
            pairingRecords: (0...64).map {
                .init(label: "device-\\($0)", data: Data([1]))
            })
        XCTAssertThrowsError(try KagiVaultArchive.seal(tooMany, password: "passphrase"))

        let tooLarge = KagiVaultArchive.Payload(pairingRecords: [
            .init(label: "device", data: Data(repeating: 1, count: KagiVaultArchive.maximumPairingRecordBytes + 1))
        ])
        XCTAssertThrowsError(try KagiVaultArchive.seal(tooLarge, password: "passphrase"))
    }

    func testNonFinitePreferenceScaleIsRejected() throws {
        let invalid = KagiVaultArchive.Payload(
            preferences: .init(fontScale: .infinity))
        XCTAssertThrowsError(try KagiVaultArchive.seal(invalid, password: "passphrase"))
    }

    func testVaultDetectionRequiresAValidContainerShape() {
        XCTAssertFalse(KagiVaultArchive.isVault(Data(#"{"note":"KAGIVAULT"}"#.utf8)))
    }

    func testTheFileNameSaysWhatItIs() {
        let name = KagiVaultArchive.suggestedFileName(
            for: Date(timeIntervalSince1970: 1_790_000_000))
        XCTAssertTrue(name.hasSuffix(".kagivault"))
        XCTAssertTrue(name.hasPrefix("KagiStore-"))
        XCTAssertFalse(name.contains(":"))
    }
}
