// Copyright (c) KagiStore. All rights reserved.

import Foundation
import XCTest
@testable import Network

/// Covers the Lockdown wire framing that the AFC/JIT tunnels depend on, plus the
/// loopback host rules that keep `installd`'s certificate check satisfiable.
final class PairingTunnelTransportTests: XCTestCase {
    func testFramingPrefixesPlistWithBigEndianByteCount() throws {
        let message: [String: Any] = ["Request": "QueryType", "Label": "KagiStore"]
        let framed = try LockdownCodec.frame(message)

        let declared = [UInt8](framed.prefix(4)).reduce(0) { ($0 << 8) | Int($1) }
        XCTAssertEqual(declared, framed.count - 4)

        let decoded = try PropertyListSerialization.propertyList(
            from: Data(framed.dropFirst(4)),
            options: [],
            format: nil
        ) as? [String: Any]
        XCTAssertEqual(decoded?["Request"] as? String, "QueryType")
        XCTAssertEqual(decoded?["Label"] as? String, "KagiStore")
    }

    func testReaderReassemblesMessagesAcrossByteChunks() throws {
        let first = try LockdownCodec.frame(["Request": "StartSession", "SessionID": "abc"])
        let second = try LockdownCodec.frame(["Status": "Complete"])

        var reader = LockdownCodec.MessageReader()
        var messages: [[String: Any]] = []

        // Feed one byte at a time — the worst case for a naive length-prefix decoder.
        for byte in (first + second) {
            reader.append(Data([byte]))
            while let message = try reader.next() {
                messages.append(message)
            }
        }

        XCTAssertEqual(messages.count, 2)
        XCTAssertEqual(messages[0]["SessionID"] as? String, "abc")
        XCTAssertEqual(messages[1]["Status"] as? String, "Complete")
    }

    func testReaderWaitsForTruncatedBody() throws {
        let framed = try LockdownCodec.frame(["Status": "Complete"])
        var reader = LockdownCodec.MessageReader()
        reader.append(framed.dropLast(3))
        XCTAssertNil(try reader.next())
    }

    func testReaderSurvivesTwoMessagesInOneChunk() throws {
        var payload = try LockdownCodec.frame(["A": 1])
        payload.append(try LockdownCodec.frame(["B": 2]))

        var reader = LockdownCodec.MessageReader()
        reader.append(payload)

        XCTAssertEqual(try reader.next()?["A"] as? Int, 1)
        XCTAssertEqual(try reader.next()?["B"] as? Int, 2)
        XCTAssertNil(try reader.next())
    }

    func testLoopbackHostRejectsAddressesInstalldCannotValidate() {
        let host = LoopbackHTTPSHost.backloopHost(salt: "3F9A-1C")
        XCTAssertTrue(host.hasSuffix(".\(LoopbackHTTPSHost.backloopZone)"))
        XCTAssertTrue(host.hasPrefix("kagi-"))
        XCTAssertNil(LoopbackHTTPSHost.validationIssue(for: host))
        XCTAssertTrue(LoopbackHTTPSHost.usesBackloopCertificate(host))

        XCTAssertNotNil(LoopbackHTTPSHost.validationIssue(for: "127.0.0.1"))
        XCTAssertNotNil(LoopbackHTTPSHost.validationIssue(for: "localhost"))
        XCTAssertNotNil(LoopbackHTTPSHost.validationIssue(for: "  "))
        XCTAssertNil(LoopbackHTTPSHost.validationIssue(for: "kagi.local"))
        XCTAssertEqual(LoopbackHTTPSHost.normalizedHost(" KAGI.LOCAL. "), "kagi.local")
        XCTAssertFalse(LoopbackHTTPSHost.usesBackloopCertificate("kagi.local"))
        XCTAssertFalse(LoopbackHTTPSHost.usesBackloopCertificate(LoopbackHTTPSHost.backloopZone))
        XCTAssertFalse(LoopbackHTTPSHost.usesBackloopCertificate("nested.kagi.backloop.dev"))
        XCTAssertNotNil(LoopbackHTTPSHost.validationIssue(for: "single-label"))
        XCTAssertNotNil(LoopbackHTTPSHost.validationIssue(for: "kagi..local"))
        XCTAssertNotNil(LoopbackHTTPSHost.validationIssue(for: "-invalid.local"))
        XCTAssertFalse(LoopbackHTTPSHost.usesBackloopCertificate("kagi.backloop.dev.attacker.example"))
    }

    func testBackloopHostSanitisesSaltIntoDNSLabel() {
        let host = LoopbackHTTPSHost.backloopHost(salt: "AA:BB::CC/../../etc")
        XCTAssertFalse(host.contains(":"))
        XCTAssertFalse(host.contains("/"))
        XCTAssertFalse(host.contains(".."))
        XCTAssertNil(LoopbackHTTPSHost.validationIssue(for: host))
    }

    func testDownloadProgressPercentTextHandlesUnknownLength() {
        var download = ManagedDownload(name: "App", remoteURL: URL(string: "https://example.com/App.ipa")!)
        XCTAssertEqual(download.progressPercentText, "—")

        download.totalBytes = 1_000
        download.bytesReceived = 250
        XCTAssertEqual(download.progressPercentText, "25%")

        download.bytesReceived = 1_000
        XCTAssertEqual(download.progressPercentText, "100%")
    }

    func testPausedDownloadsKeepReportedProgressForResume() {
        var download = ManagedDownload(name: "App", remoteURL: URL(string: "https://example.com/App.ipa")!)
        download.status = .paused
        download.totalBytes = 4_000
        download.bytesReceived = 3_000
        XCTAssertEqual(download.progress ?? 0, 0.75, accuracy: 0.0001)
        // A resumed background transfer continues from `bytesReceived`, so the overlay must
        // not snap back to 0% when the entry returns to the queue.
        XCTAssertEqual(download.progressPercentText, "75%")
    }

    func testBackloopHostFallsBackForEmptySalt() {
        let host = LoopbackHTTPSHost.backloopHost(salt: "!!!")
        XCTAssertEqual(host, "kagi-device.backloop.dev")
        XCTAssertEqual(LoopbackHTTPSHost.backloopHost(salt: "１２３"), "kagi-device.backloop.dev")
    }
}
