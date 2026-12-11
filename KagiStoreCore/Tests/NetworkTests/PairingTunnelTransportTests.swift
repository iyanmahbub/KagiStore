// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Security
import XCTest
@testable import KagiStoreNetwork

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

    func testAFCPacketEncodesCFA6LPAAHeaderAndRoundTripsPayload() throws {
        let payload = Data("/PublicStaging/Test.ipa\0".utf8)
        let packet = AFCPacket(
            packetNumber: 7,
            operation: AFCPacketOperation.fileOpen.rawValue,
            payload: payload
        )

        let encoded = try AFCPacketCodec.encode(packet)
        let bytes = [UInt8](encoded)
        XCTAssertEqual(Data(bytes.prefix(8)), Data("CFA6LPAA".utf8))
        XCTAssertEqual(encoded.count, AFCPacketCodec.headerLength + payload.count)
        XCTAssertEqual(try AFCPacketCodec.packetLength(inHeader: Data(bytes.prefix(40))), encoded.count)
        let encodedLength = Data(bytes[8..<16]).withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) }
        XCTAssertEqual(UInt64(littleEndian: encodedLength), UInt64(encoded.count))

        let decoded = try AFCPacketCodec.decode(encoded)
        XCTAssertEqual(decoded, packet)

        let response = AFCPacket(
            packetNumber: 8,
            operation: AFCPacketOperation.status.rawValue,
            payload: Data(repeating: 0, count: 8)
        )
        let parsedResponse = try AFCPacketCodec.decode(AFCPacketCodec.encode(response))
        XCTAssertEqual(parsedResponse.packetNumber, 8)
        XCTAssertEqual(parsedResponse.operation, AFCPacketOperation.status.rawValue)
        XCTAssertEqual(parsedResponse.payload.count, 8)
    }

    func testAFCPacketRejectsInvalidMagicAndInconsistentLengths() throws {
        var packet = try AFCPacketCodec.encode(AFCPacket(packetNumber: 1, operation: 3, payload: Data()))
        packet[0] = 0
        XCTAssertThrowsError(try AFCPacketCodec.decode(packet))

        packet[0] = 0x43
        packet[8] = 0
        XCTAssertThrowsError(try AFCPacketCodec.decode(packet))
    }

    func testStartServiceSSLFlagAndClassicPairingCredentialParsing() throws {
        XCTAssertTrue(LockdownCodec.serviceRequiresSSL(true))
        XCTAssertTrue(LockdownCodec.serviceRequiresSSL(NSNumber(value: 1)))
        XCTAssertFalse(LockdownCodec.serviceRequiresSSL(false))
        XCTAssertFalse(LockdownCodec.serviceRequiresSSL(nil))

        let propertyList: [String: Any] = [
            "HostID": "host-id",
            "SystemBUID": "system-buid",
            "HostCertificate": Data([1, 2, 3]),
            "HostPrivateKey": Data([4, 5, 6]),
            "RootCertificate": Data([7, 8, 9])
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: propertyList, format: .xml, options: 0)
        let record = try PairingFileValidator.validate(data)
        let credentials = try LockdownTLSCredentials.validated(from: record)
        XCTAssertEqual(credentials.hostID, "host-id")
        XCTAssertEqual(credentials.systemBUID, "system-buid")
        XCTAssertEqual(credentials.hostCertificate, Data([1, 2, 3]))
        XCTAssertEqual(credentials.hostPrivateKey, Data([4, 5, 6]))
        XCTAssertEqual(credentials.rootCertificate, Data([7, 8, 9]))
        XCTAssertThrowsError(try LockdownTLSCredentials.validated(from: PairingFileRecord(
            format: .remotePairing,
            data: data,
            deviceIdentifier: nil
        )))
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

        guard messages.count == 2 else {
            return XCTFail("Expected 2 messages, got \(messages.count).")
        }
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

        XCTAssertNil(LoopbackHTTPSHost.validationIssue(for: "127.0.0.1"))
        XCTAssertNil(LoopbackHTTPSHost.validationIssue(for: "localhost"))
        XCTAssertNil(LoopbackHTTPSHost.validationIssue(for: "192.168.1.12"))
        XCTAssertNil(LoopbackHTTPSHost.validationIssue(for: "::1"))
        XCTAssertNil(LoopbackHTTPSHost.validationIssue(for: "  localhost  "))
        XCTAssertNotNil(LoopbackHTTPSHost.validationIssue(for: "  "))
        XCTAssertNotNil(LoopbackHTTPSHost.validationIssue(for: "999.999.1.1"))
        XCTAssertEqual(LoopbackHTTPSHost.certificateSubjectAlternativeNames(for: "localhost"), ["localhost", "127.0.0.1"])
        XCTAssertEqual(LoopbackHTTPSHost.ipAddressBytes(for: "::1")?.count, 16)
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

    func testDownloadProgressPercentTextHandlesUnknownLength() throws {
        var download = ManagedDownload(
            name: "App",
            remoteURL: try XCTUnwrap(URL(string: "https://example.com/App.ipa"))
        )
        XCTAssertEqual(download.progressPercentText, "—")

        download.totalBytes = 1_000
        download.bytesReceived = 250
        XCTAssertEqual(download.progressPercentText, "25%")

        download.bytesReceived = 1_000
        XCTAssertEqual(download.progressPercentText, "100%")
    }

    func testPausedDownloadsKeepReportedProgressForResume() throws {
        var download = ManagedDownload(
            name: "App",
            remoteURL: try XCTUnwrap(URL(string: "https://example.com/App.ipa"))
        )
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

    func testLocalTrustProfileExportsOnlyPublicRootAndAllowsRemoval() throws {
        let uuid = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE") ?? UUID()
        let profileData = try LocalHTTPSCertificateAuthority.trustProfileData(uuid: uuid)
        let profile = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: profileData, format: nil) as? [String: Any]
        )
        let payloads = try XCTUnwrap(profile["PayloadContent"] as? [[String: Any]])
        let certificatePayload = try XCTUnwrap(payloads.first)
        let certificate = try XCTUnwrap(certificatePayload["PayloadContent"] as? Data)

        XCTAssertEqual(profile["PayloadRemovalDisallowed"] as? Bool, false)
        XCTAssertEqual(certificatePayload["PayloadType"] as? String, "com.apple.security.root")
        XCTAssertNotNil(SecCertificateCreateWithData(nil, certificate as CFData))
        XCTAssertNil(certificatePayload["PrivateKey"])
    }

    func testGeneratedLocalCertificateChainsToRootAndCoversLoopbackHost() throws {
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits as String: 2_048
        ]
        let rootKey = try XCTUnwrap(SecKeyCreateRandomKey(attributes as CFDictionary, nil))
        let rootPublicKey = try XCTUnwrap(SecKeyCopyPublicKey(rootKey))
        let leafKey = try XCTUnwrap(SecKeyCreateRandomKey(attributes as CFDictionary, nil))
        let leafPublicKey = try XCTUnwrap(SecKeyCopyPublicKey(leafKey))
        let now = Date()
        let rootData = try X509CertificateBuilder.create(.init(
            subject: "KagiStore Test Root",
            issuer: "KagiStore Test Root",
            publicKey: rootPublicKey,
            authorityPublicKey: rootPublicKey,
            signingKey: rootKey,
            serialNumber: Data([1]),
            notBefore: now.addingTimeInterval(-60),
            notAfter: now.addingTimeInterval(3_600),
            isCertificateAuthority: true,
            subjectAlternativeNames: []
        ))
        let leafData = try X509CertificateBuilder.create(.init(
            subject: "localhost",
            issuer: "KagiStore Test Root",
            publicKey: leafPublicKey,
            authorityPublicKey: rootPublicKey,
            signingKey: rootKey,
            serialNumber: Data([2]),
            notBefore: now.addingTimeInterval(-60),
            notAfter: now.addingTimeInterval(3_600),
            isCertificateAuthority: false,
            subjectAlternativeNames: ["localhost", "127.0.0.1", "::1"]
        ))
        let rootCertificate = try XCTUnwrap(SecCertificateCreateWithData(nil, rootData as CFData))
        let leafCertificate = try XCTUnwrap(SecCertificateCreateWithData(nil, leafData as CFData))
        let policy = SecPolicyCreateSSL(true, "localhost" as CFString)
        var trust: SecTrust?
        XCTAssertEqual(SecTrustCreateWithCertificates([leafCertificate, rootCertificate] as CFArray, policy, &trust), errSecSuccess)
        let resolvedTrust = try XCTUnwrap(trust)
        XCTAssertEqual(SecTrustSetAnchorCertificates(resolvedTrust, [rootCertificate] as CFArray), errSecSuccess)
        XCTAssertEqual(SecTrustSetAnchorCertificatesOnly(resolvedTrust, true), errSecSuccess)
        var trustError: CFError?

        XCTAssertTrue(SecTrustEvaluateWithError(resolvedTrust, &trustError), trustError?.localizedDescription ?? "Certificate validation failed")

        let loopbackPolicy = SecPolicyCreateSSL(true, "127.0.0.1" as CFString)
        var loopbackTrust: SecTrust?
        XCTAssertEqual(SecTrustCreateWithCertificates([leafCertificate, rootCertificate] as CFArray, loopbackPolicy, &loopbackTrust), errSecSuccess)
        let resolvedLoopbackTrust = try XCTUnwrap(loopbackTrust)
        XCTAssertEqual(SecTrustSetAnchorCertificates(resolvedLoopbackTrust, [rootCertificate] as CFArray), errSecSuccess)
        XCTAssertEqual(SecTrustSetAnchorCertificatesOnly(resolvedLoopbackTrust, true), errSecSuccess)
        var loopbackError: CFError?
        XCTAssertTrue(
            SecTrustEvaluateWithError(resolvedLoopbackTrust, &loopbackError),
            loopbackError?.localizedDescription ?? "IPv4 SAN validation failed"
        )

        let ipv6Policy = SecPolicyCreateSSL(true, "::1" as CFString)
        var ipv6Trust: SecTrust?
        XCTAssertEqual(SecTrustCreateWithCertificates([leafCertificate, rootCertificate] as CFArray, ipv6Policy, &ipv6Trust), errSecSuccess)
        let resolvedIPv6Trust = try XCTUnwrap(ipv6Trust)
        XCTAssertEqual(SecTrustSetAnchorCertificates(resolvedIPv6Trust, [rootCertificate] as CFArray), errSecSuccess)
        XCTAssertEqual(SecTrustSetAnchorCertificatesOnly(resolvedIPv6Trust, true), errSecSuccess)
        var ipv6Error: CFError?
        XCTAssertTrue(SecTrustEvaluateWithError(resolvedIPv6Trust, &ipv6Error), ipv6Error?.localizedDescription ?? "IPv6 SAN validation failed")
    }
}
