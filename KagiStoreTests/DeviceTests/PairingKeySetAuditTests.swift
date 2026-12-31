//
//  PairingKeySetAuditTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// The audit that runs between "this file is a pairing record" and "hand it to a
/// transport".
///
/// Fixtures are built here in memory rather than committed as files, because every
/// fault under test is a fault of the *shape* of the record: a duplicated key, a PEM
/// block where DER belongs, a length field that lies. Invented fixtures name invented
/// devices, so nothing here depends on a real phone or a real certificate.
///
/// **These tests have not been executed.** There is no Swift toolchain in the
/// environment where they were written.
final class PairingKeySetAuditTests: XCTestCase {

    /// A DER SEQUENCE holding one INTEGER: 30 03 02 01 01.
    private let validDER = "MAMCAQE="
    /// The same, with a long-form length that agrees: 30 81 03 02 01 01.
    private let validLongFormDER = "MIEDAgEB"
    /// A length field that declares five bytes and has three: 30 05 02 01 01.
    private let truncatedDER = "MAUCAQE="

    private func lockdownPlist(
        omit: [String] = [], extra: String = "", certificate: String? = nil,
        privateKey: String? = nil
    ) -> Data {
        func field(_ key: String, _ body: String) -> String {
            omit.contains(key) ? "" : "<key>\(key)</key>\(body)\n"
        }
        let certificateData = certificate ?? "<data>\(validDER)</data>"
        let keyData = privateKey ?? "<data>\(validDER)</data>"
        var text = """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" \
            "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0"><dict>
            """
        text += field("DeviceID", "<string>00008110-000000000000001E</string>")
        text += field("DeviceName", "<string>Test iPhone</string>")
        text += field("HostID", "<string>6F1C1A2B-0000-4000-8000-000000000001</string>")
        text += field("SystemBUID", "<string>6F1C1A2B-0000-4000-8000-000000000002</string>")
        text += field("HostCertificate", certificateData)
        text += field("RootCertificate", certificateData)
        text += field("DeviceCertificate", certificateData)
        text += field("HostPrivateKey", keyData)
        text += field("RootPrivateKey", certificateData)
        text += extra
        text += "</dict></plist>"
        return Data(text.utf8)
    }

    // MARK: - A record that is fine

    func testAWellFormedLockdownRecordIsUsable() throws {
        let report = try PairingKeySetAudit.audit(lockdownPlist())
        XCTAssertEqual(report.format, .lockdown)
        XCTAssertTrue(report.isUsable)
        XCTAssertEqual(report.issues, [])
        XCTAssertEqual(
            report.absentOptionalKeys, ["EscrowBag", "WiFiMACAddress"])
        XCTAssertTrue(report.presentKeys.contains("HostPrivateKey"))
    }

    func testALongFormDERLengthIsAccepted() throws {
        let report = try PairingKeySetAudit.audit(lockdownPlist(certificate: "<data>\(validLongFormDER)</data>"))
        XCTAssertTrue(report.isUsable)
    }

    // MARK: - Fatal faults

    func testADuplicateKeyMakesTheRecordUnusable() throws {
        // Two HostID entries. A plist reader keeps one and tells nobody.
        let data = lockdownPlist(extra: "<key>HostID</key><string>OTHER-HOST</string>")
        let report = try PairingKeySetAudit.audit(data)
        XCTAssertFalse(report.isUsable)
        XCTAssertEqual(report.issues, [.duplicateKey("HostID")])
    }

    func testADuplicateKeyInAnUnparseableRecordIsStillNamed() throws {
        // Both faults at once: the text is not a plist, but the duplication is the
        // useful thing to report, so the caller learns what to fix.
        let text = """
            <plist><dict><key>HostID</key><string>a</string><key>HostID</key>
            """
        let report = try PairingKeySetAudit.audit(Data(text.utf8))
        XCTAssertFalse(report.isUsable)
        XCTAssertEqual(report.issues, [.duplicateKey("HostID")])
    }

    func testPEMTextWhereDERBelongsIsRefused() throws {
        let pem = "<string>-----BEGIN CERTIFICATE-----\\nMIIB\\n-----END CERTIFICATE-----</string>"
        let report = try PairingKeySetAudit.audit(lockdownPlist(certificate: pem))
        XCTAssertFalse(report.isUsable)
        XCTAssertEqual(
            report.issues,
            [
                .textEncodedMaterial("DeviceCertificate"),
                .textEncodedMaterial("HostCertificate"),
                .textEncodedMaterial("RootCertificate"),
            ])
    }

    func testDERThatIsNotASequenceIsRefused() throws {
        // 02 01 01: an INTEGER, not a SEQUENCE.
        let report = try PairingKeySetAudit.audit(
            lockdownPlist(certificate: "<data>AgEB</data>"))
        XCTAssertTrue(report.issues.contains(.notDERSequence("HostCertificate")))
        XCTAssertFalse(report.isUsable)
    }

    func testALengthThatRunsPastTheBytesIsRefused() throws {
        let report = try PairingKeySetAudit.audit(
            lockdownPlist(certificate: "<data>\(truncatedDER)</data>"))
        XCTAssertTrue(report.issues.contains(.truncatedDER("HostCertificate")))
        XCTAssertFalse(report.isUsable)
    }

    func testAnEmptyFieldIsRefused() throws {
        let report = try PairingKeySetAudit.audit(
            lockdownPlist(privateKey: "<data></data>"))
        XCTAssertTrue(report.issues.contains(.emptyField("HostPrivateKey")))
        XCTAssertFalse(report.isUsable)
    }

    func testAMissingRequiredKeyIsNamed() throws {
        let report = try PairingKeySetAudit.audit(lockdownPlist(omit: ["RootPrivateKey"]))
        XCTAssertTrue(report.issues.contains(.missingRequiredKey("RootPrivateKey")))
        XCTAssertFalse(report.isUsable)
    }

    func testAFieldLargerThanTheCapIsRefusedWithoutParsingIt() throws {
        // 20 KB of DER-looking bytes: over the 16 KiB cap the signer will accept.
        var oversized = Data([0x30, 0x82, 0x4E, 0x20])
        oversized.append(Data(repeating: 0x00, count: 20_000))
        let base64 = oversized.base64EncodedString()
        let report = try PairingKeySetAudit.audit(
            lockdownPlist(certificate: "<data>\(base64)</data>"))
        XCTAssertTrue(
            report.issues.contains(
                .fieldTooLarge("HostCertificate", limit: PairingKeySetAudit.maximumFieldBytes)))
        XCTAssertFalse(report.isUsable)
    }

    func testAnOversizedRecordIsRefusedBeforePlistParsing() {
        let data = Data(repeating: 0x41, count: PairingRecord.maximumImportSize + 1)
        XCTAssertThrowsError(try PairingKeySetAudit.audit(data)) { error in
            XCTAssertEqual(error as? PairingRecord.PairingError, .tooLarge)
        }
    }

    func testSomethingThatIsNotAPlistIsRefused() {
        XCTAssertThrowsError(try PairingKeySetAudit.audit(Data("hello".utf8))) { error in
            guard case .unreadable = (error as? PairingRecord.PairingError) else {
                return XCTFail("expected an unreadable record, got \(error)")
            }
        }
    }

    // MARK: - RemotePairing shape

    private func remotePairingPlist(publicKey: String, privateKey: String) -> Data {
        let text = """
            <plist version="1.0"><dict>
            <key>identifier</key><string>HOST-IDENTITY-1</string>
            <key>public_key</key>\(publicKey)
            <key>private_key</key>\(privateKey)
            </dict></plist>
            """
        return Data(text.utf8)
    }

    func testARemotePairingRecordIsAuditedAsOne() throws {
        let key = Data(repeating: 0x11, count: 32).base64EncodedString()
        let report = try PairingKeySetAudit.audit(
            remotePairingPlist(
                publicKey: "<data>\(key)</data>",
                privateKey: "<data>\(key)</data>"))
        XCTAssertEqual(report.format, .remotePairing)
        // Equal halves cannot be a key pair, so this is unusable even though every
        // field is present and every type is right.
        XCTAssertFalse(report.isUsable)
        XCTAssertTrue(report.issues.contains(.identicalKeyPair("public_key/private_key")))
    }

    func testAMissingRemotePairingKeyIsNamed() throws {
        let text = """
            <plist version="1.0"><dict>
            <key>identifier</key><string>HOST-IDENTITY-1</string>
            <key>public_key</key><data>ERERERERERERERERERERERERERERERERERERERERERE=</data>
            </dict></plist>
            """
        let report = try PairingKeySetAudit.audit(Data(text.utf8))
        XCTAssertTrue(report.issues.contains(.missingRequiredKey("private_key")))
        XCTAssertFalse(report.isUsable)
    }

    // MARK: - DER helpers

    func testDERLengthsAreReadCorrectly() {
        XCTAssertEqual(PairingKeySetAudit.derBodyLength([0x30, 0x03, 0x02, 0x01, 0x01]), 3)
        XCTAssertEqual(
            PairingKeySetAudit.derBodyLength([0x30, 0x81, 0x03, 0x02, 0x01, 0x01]), 3)
        XCTAssertNil(PairingKeySetAudit.derBodyLength([0x30]))
        XCTAssertNil(PairingKeySetAudit.derBodyLength([0x02, 0x01, 0x01]))
        XCTAssertNil(PairingKeySetAudit.derBodyLength([0x30, 0x82, 0x00]))
    }

    func testBinaryPlistsAreNotScannedAsText() {
        // A binary plist begins "bplist00"; scanning it for <key> would be nonsense.
        let binary = Data("bplist00".utf8) + Data(repeating: 0, count: 8)
        XCTAssertNil(PairingKeySetAudit.duplicateKeys(in: binary))
    }
}
