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
