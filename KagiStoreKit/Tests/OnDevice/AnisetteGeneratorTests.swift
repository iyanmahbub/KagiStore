//
//  AnisetteGeneratorTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
@testable import KagiStoreKit

final class AnisetteGeneratorTests: XCTestCase {
    func testMachineIdentifierReusesOnlyValidSixteenByteRecord() throws {
        let generator = AnisetteGenerator(transport: { _ in
            throw URLError(.unsupportedURL)
        })
        let valid = Data(repeating: 0x2A, count: 16)
        let record = AnisetteProvisioningRecord(identifierBase64: valid.base64EncodedString())
        XCTAssertEqual(generator.machineIdentifier(from: record), valid)

        let invalidRecord = AnisetteProvisioningRecord(
            identifierBase64: Data(repeating: 0x01, count: 15).base64EncodedString())
        let generated = generator.machineIdentifier(from: invalidRecord)
        XCTAssertEqual(generated.count, 16)
        XCTAssertNotEqual(generated, Data(repeating: 0x01, count: 15))
    }

    func testAnisetteHeadersUseStableNonzeroClientSerial() throws {
        let serial = AnisetteGenerator.defaultClientSerialNumber
        XCTAssertEqual(serial, "C02000000000")

        let v3 = AnisetteGenerator.v3HeaderValues(
            ["X-Apple-I-MD": "otp", "X-Apple-I-MD-M": "machine"],
            deviceID: "device",
            localUserID: "local",
            clientTime: "2026-12-30T00:00:00Z")
        XCTAssertEqual(v3["X-Apple-I-SRL-NO"], serial)

        let legacy = AnisetteGenerator.legacyHeaderValues(
            ["X-Apple-I-MD": "otp", "X-Apple-I-MD-M": "machine"],
            deviceID: "device",
            localUserID: "local",
            clientTime: "2026-12-30T00:00:00Z")
        XCTAssertEqual(legacy["X-Apple-I-SRL-NO"], serial)
    }

    func testCatalogRequiresAnExplicitEndpointAndRejectsPublicPlainHTTP() throws {
        XCTAssertNil(AnisetteServerCatalog.validatedServerURL("http://anisette.example.test"))
        XCTAssertNil(AnisetteServerCatalog.validatedServerURL(AnisetteServerCatalog.defaultURLString))
        XCTAssertTrue(AnisetteServerCatalog.serverURLStrings.isEmpty)
        XCTAssertEqual(
            AnisetteServerCatalog.validatedServerURL("http://192.168.1.12:8080")?.host,
            "192.168.1.12")
        XCTAssertEqual(
            AnisetteServerCatalog.canonicalServerURL("https://self-host.example.test")?.host,
            "self-host.example.test")
    }

    func testSavedCatalogAcceptsOnlyValidatedUniqueUserEndpoints() throws {
        let suite = "AnisetteCatalogTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(
            "https://one.example.test\nhttp://public.example.test\nhttps://one.example.test\nhttp://192.168.1.4:8080",
            forKey: AnisetteServerCatalog.savedEndpointsDefaultsKey)

        let endpoints = AnisetteServerCatalog.savedUserEndpoints(defaults: defaults)
        XCTAssertEqual(endpoints.map(\.host), ["one.example.test", "192.168.1.4"])
    }

    func testIdentityReuseRequiresSameEndpointOrExplicitMatchingFamily() throws {
        let first = try XCTUnwrap(URL(string: "https://one.example.test"))
        let second = try XCTUnwrap(URL(string: "https://two.example.test"))
        XCTAssertTrue(AnisetteServerCatalog.canReuseIdentity(from: first, to: first))
        XCTAssertFalse(AnisetteServerCatalog.canReuseIdentity(from: first, to: second))
        XCTAssertFalse(
            AnisetteServerCatalog.canReuseIdentity(
                from: first, to: second,
                sourceCompatibilityGroup: "mac-adi",
                targetCompatibilityGroup: nil))
        XCTAssertTrue(
            AnisetteServerCatalog.canReuseIdentity(
                from: first, to: second,
                sourceCompatibilityGroup: "mac-adi",
                targetCompatibilityGroup: " MAC-ADI "))
        XCTAssertFalse(
            AnisetteServerCatalog.canReuseIdentity(
                from: first, to: second,
                sourceCompatibilityGroup: "mac-adi",
                targetCompatibilityGroup: "windows-adi"))
    }

    func testProvisioningStepDeadlineCancelsAnOverlongOperation() async throws {
        XCTAssertEqual(URLSessionAnisetteProvisioningSocket.maximumStepTimeout, 15)
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let socket = session.webSocketTask(
            with: try XCTUnwrap(URL(string: "wss://127.0.0.1/provisioning-test")))

        do {
            _ = try await URLSessionAnisetteProvisioningSocket.withStepTimeout(
                seconds: 0.01,
                socketTask: socket
            ) {
                try await Task.sleep(nanoseconds: 100_000_000)
                return true
            }
            XCTFail("An overlong provisioning step must time out.")
        } catch is AnisetteProvisioningStepTimeout {
            // Expected: the per-step deadline wins and cancels the socket.
        }
    }

    func testSnapshotCacheRequiresMatchingProvisioningStateAndExpires() async throws {
        let cache = AnisetteSnapshotCache(lifetime: 20)
        let server = try XCTUnwrap(URL(string: "https://anisette.example.test"))
        let record = AnisetteProvisioningRecord(identifierBase64: "same")
        let bundle = AnisetteHeaderBundle(clientInfo: "client", userAgent: "agent", headers: ["X-Apple-I-MD": "otp"])
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        await cache.store((bundle, record), for: server, existingRecord: record, now: now)

        let fresh = await cache.recentSnapshot(
            for: server, existingRecord: record, now: now.addingTimeInterval(19))
        let mismatched = await cache.recentSnapshot(
            for: server,
            existingRecord: AnisetteProvisioningRecord(identifierBase64: "other"),
            now: now.addingTimeInterval(1))
        let expired = await cache.recentSnapshot(
            for: server, existingRecord: record, now: now.addingTimeInterval(20))
        XCTAssertNotNil(fresh)
        XCTAssertNil(mismatched)
        XCTAssertNil(expired)
    }
}
