// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import XCTest
@testable import KagiStoreNetwork

final class FastProfileRenewalTests: XCTestCase {
    func testRenewalUsesOnlyProfileInstallOperationsAndDoesNotUploadOrInstallIPA() async throws {
        let transport = RenewalTransportSpy()
        let installer = AFCTunnelInstaller(transport: transport)
        let pairingData = try makePairingRecord()
        let profiles = [
            AFCTunnelProfileRenewal(bundleIdentifier: "com.example.reader", profileData: Data([0x01])),
            AFCTunnelProfileRenewal(bundleIdentifier: "com.example.reader.Share", profileData: Data([0x02]))
        ]

        try await installer.renewProfiles(profiles, pairingData: pairingData)
        let events = await transport.events

        XCTAssertEqual(events.filter { $0 == "connect" }.count, 1)
        XCTAssertEqual(events.filter { $0 == "renew:com.example.reader" }.count, 1)
        XCTAssertEqual(events.filter { $0 == "renew:com.example.reader.Share" }.count, 1)
        XCTAssertFalse(events.contains("upload"))
        XCTAssertFalse(events.contains("installIPA"))
        XCTAssertEqual(events.last, "disconnect")
    }

    func testRenewalRejectsEmptyOrDuplicateProfileAssignmentsBeforeConnecting() async throws {
        let transport = RenewalTransportSpy()
        let installer = AFCTunnelInstaller(transport: transport)
        let pairingData = try makePairingRecord()

        do {
            try await installer.renewProfiles([], pairingData: pairingData)
            XCTFail("An empty profile set should be rejected.")
        } catch {
            XCTAssertTrue(error is KagiError)
        }

        do {
            try await installer.renewProfiles([
                AFCTunnelProfileRenewal(bundleIdentifier: "com.example.reader", profileData: Data([0x01])),
                AFCTunnelProfileRenewal(bundleIdentifier: "com.example.reader", profileData: Data([0x02]))
            ], pairingData: pairingData)
            XCTFail("Duplicate bundle identifiers should be rejected.")
        } catch {
            XCTAssertTrue(error is KagiError)
        }

        let events = await transport.events
        XCTAssertTrue(events.isEmpty)
    }

    private func makePairingRecord() throws -> Data {
        try PropertyListSerialization.data(
            fromPropertyList: [
                "HostID": "host-id",
                "SystemBUID": "system-id",
                "HostCertificate": Data([0x01]),
                "HostPrivateKey": Data([0x02]),
                "DeviceID": "00008110-0011223344556677"
            ],
            format: .xml,
            options: 0
        )
    }
}

private actor RenewalTransportSpy: AFCTunnelTransport {
    private(set) var events: [String] = []

    func connect(host: String, pairingRecord: PairingFileRecord) async throws {
        events.append("connect")
    }

    func startHeartbeat() async throws {
        events.append("heartbeat")
    }

    func uploadIPA(from localURL: URL, to remotePath: String) async throws {
        events.append("upload")
    }

    func install(remotePath: String, bundleIdentifier: String) async throws {
        events.append("installIPA")
    }

    func removeItem(at remotePath: String) async throws {
        events.append("remove")
    }

    func renewProvisioningProfile(bundleIdentifier: String, profileData: Data) async throws {
        events.append("renew:\(bundleIdentifier)")
    }

    func disconnect() async {
        events.append("disconnect")
    }
}
