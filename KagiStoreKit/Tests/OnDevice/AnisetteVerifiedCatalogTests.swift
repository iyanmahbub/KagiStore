//
//  AnisetteVerifiedCatalogTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import CryptoKit
import Foundation
import XCTest
@testable import KagiStoreKit

final class AnisetteVerifiedCatalogTests: XCTestCase {
    private func makeSignedCatalog(
        servers: [AnisetteCatalogPayload.Server]? = nil,
        generatedAt: Date,
        expiresAt: Date,
        keyID: String = "test-root"
    ) throws -> (AnisetteSignedCatalog, Data) {
        let key = Curve25519.Signing.PrivateKey()
        let payload = AnisetteCatalogPayload(
            generatedAtUTC: ISO8601DateFormatter().string(from: generatedAt),
            expiresAtUTC: ISO8601DateFormatter().string(from: expiresAt),
            keyID: keyID,
            servers: servers ?? [
                .init(
                    id: "server-a",
                    url: "https://anisette.example.test",
                    protocolVersion: "v3",
                    adiImplementation: "mac-adi-v3",
                    compatibilityGroup: "mac-adi-v3",
                    capabilities: ["client_info_v3", "provision_v3", "headers_v3"])
            ])
        let message = try AnisetteCatalogVerifier.canonicalPayloadData(for: payload)
        let signature = try key.signature(for: message)
        return (
            AnisetteSignedCatalog(
                payload: payload,
                signatureBase64: signature.base64EncodedString()),
            key.publicKey.rawRepresentation
        )
    }

    func testProductionCatalogRemainsDisabledWithoutProvisionedTrustRoot() {
        XCTAssertTrue(AnisetteCatalogTrust.trustedPublicKeys.isEmpty)
        XCTAssertNil(AnisetteGenerator.serverManifestURL)
    }

    func testManifestURLRequiresPinnedTrustAndHTTPS() throws {
        let key = Data(repeating: 0x42, count: 32)
        let dictionary: [String: Any] = [
            AnisetteGenerator.serverManifestInfoPlistKey: "https://catalog.example.test/anisette.json"
        ]
        XCTAssertEqual(
            AnisetteGenerator.serverManifestURL(from: dictionary, trustedPublicKeys: ["root": key])?.absoluteString,
            "https://catalog.example.test/anisette.json")
        XCTAssertNil(AnisetteGenerator.serverManifestURL(from: dictionary, trustedPublicKeys: [:]))

        let insecure: [String: Any] = [
            AnisetteGenerator.serverManifestInfoPlistKey: "http://catalog.example.test/anisette.json"
        ]
        XCTAssertNil(AnisetteGenerator.serverManifestURL(from: insecure, trustedPublicKeys: ["root": key]))
    }

    func testTrustStoreSupportsOverlappingKeysDuringRotation() throws {
        let oldKey = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation
        let newKey = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation
        let configured = AnisetteCatalogTrust.trustedPublicKeys(from: [
            AnisetteCatalogTrust.infoPlistKey: [
                "kagistore-anisette-old": oldKey.base64EncodedString(),
                "kagistore-anisette-new": newKey.base64EncodedString(),
            ]
        ])

        XCTAssertEqual(configured["kagistore-anisette-old"], oldKey)
        XCTAssertEqual(configured["kagistore-anisette-new"], newKey)
    }

    func testTrustStoreRejectsMalformedOrOversizedKeySetsAsAWhole() {
        let malformed = AnisetteCatalogTrust.trustedPublicKeys(from: [
            AnisetteCatalogTrust.infoPlistKey: [
                "good": Data(repeating: 1, count: 32).base64EncodedString(),
                "bad": "not-base64",
            ]
        ])
        XCTAssertTrue(malformed.isEmpty)

        let oversized = Dictionary(
            uniqueKeysWithValues: (0...AnisetteCatalogTrust.maximumTrustedKeyCount).map {
                ("key-\($0)", Data(repeating: UInt8($0), count: 32).base64EncodedString())
            })
        XCTAssertTrue(
            AnisetteCatalogTrust.trustedPublicKeys(from: [
                AnisetteCatalogTrust.infoPlistKey: oversized
            ]).isEmpty)
    }

    func testAcceptsCatalogOnlyWhenSignatureAndPinnedKeyMatch() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let (catalog, publicKey) = try makeSignedCatalog(
            generatedAt: now.addingTimeInterval(-60),
            expiresAt: now.addingTimeInterval(3_600))

        XCTAssertNotNil(
            AnisetteCatalogVerifier.verify(
                catalog, trustedPublicKeys: ["test-root": publicKey], now: now))
        XCTAssertNil(
            AnisetteCatalogVerifier.verify(
                catalog, trustedPublicKeys: [:], now: now))
        XCTAssertNil(
            AnisetteCatalogVerifier.verify(
                catalog, trustedPublicKeys: ["other-root": publicKey], now: now))
    }

    func testRejectsTamperingAfterSignatureWasCreated() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let (catalog, publicKey) = try makeSignedCatalog(
            generatedAt: now.addingTimeInterval(-60),
            expiresAt: now.addingTimeInterval(3_600))
        let altered = AnisetteCatalogPayload(
            generatedAtUTC: catalog.payload.generatedAtUTC,
            expiresAtUTC: catalog.payload.expiresAtUTC,
            keyID: catalog.payload.keyID,
            servers: [])
        let tampered = AnisetteSignedCatalog(
            payload: altered,
            signatureBase64: catalog.signatureBase64)
        XCTAssertNil(
            AnisetteCatalogVerifier.verify(
                tampered, trustedPublicKeys: ["test-root": publicKey], now: now))
    }

    func testRejectsExpiredFutureAndOverlongCatalogs() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let (expired, key) = try makeSignedCatalog(
            generatedAt: now.addingTimeInterval(-7_200),
            expiresAt: now.addingTimeInterval(-1))
        XCTAssertNil(AnisetteCatalogVerifier.verify(expired, trustedPublicKeys: ["test-root": key], now: now))

        let (future, futureKey) = try makeSignedCatalog(
            generatedAt: now.addingTimeInterval(600),
            expiresAt: now.addingTimeInterval(3_600))
        XCTAssertNil(AnisetteCatalogVerifier.verify(future, trustedPublicKeys: ["test-root": futureKey], now: now))

        let (longLived, longKey) = try makeSignedCatalog(
            generatedAt: now.addingTimeInterval(-1),
            expiresAt: now.addingTimeInterval(AnisetteCatalogVerifier.maximumCatalogAge + 1))
        XCTAssertNil(AnisetteCatalogVerifier.verify(longLived, trustedPublicKeys: ["test-root": longKey], now: now))
    }

    func testRejectsInsecureEndpointsUnknownCapabilitiesAndDuplicateServers() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let invalidServers: [[AnisetteCatalogPayload.Server]] = [
            [
                .init(
                    id: "a", url: "http://anisette.example.test", protocolVersion: "v3",
                    adiImplementation: "mac-adi", compatibilityGroup: "family",
                    capabilities: ["client_info_v3", "provision_v3", "headers_v3"])
            ],
            [
                .init(
                    id: "a", url: "https://anisette.example.test", protocolVersion: "v3",
                    adiImplementation: "mac-adi", compatibilityGroup: nil,
                    capabilities: ["client_info_v3", "provision_v3", "headers_v3", "arbitrary"])
            ],
            [
                .init(
                    id: "a", url: "https://anisette.example.test", protocolVersion: "v3",
                    adiImplementation: "mac-adi", compatibilityGroup: nil,
                    capabilities: ["client_info_v3", "provision_v3", "headers_v3"]),
                .init(
                    id: "b", url: "https://anisette.example.test", protocolVersion: "v3",
                    adiImplementation: "mac-adi", compatibilityGroup: nil,
                    capabilities: ["client_info_v3", "provision_v3", "headers_v3"]),
            ],
        ]
        for servers in invalidServers {
            let (catalog, key) = try makeSignedCatalog(
                servers: servers,
                generatedAt: now.addingTimeInterval(-10),
                expiresAt: now.addingTimeInterval(3_600))
            XCTAssertNil(
                AnisetteCatalogVerifier.verify(
                    catalog, trustedPublicKeys: ["test-root": key], now: now))
        }
    }

    func testCompatibilityGroupOnlyWorksInsideVerifiedCatalog() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let servers = [
            AnisetteCatalogPayload.Server(
                id: "one", url: "https://one.example.test", protocolVersion: "v3",
                adiImplementation: "mac-adi-v3", compatibilityGroup: "mac-family",
                capabilities: ["client_info_v3", "provision_v3", "headers_v3"]),
            AnisetteCatalogPayload.Server(
                id: "two", url: "https://two.example.test", protocolVersion: "v3",
                adiImplementation: "mac-adi-v3", compatibilityGroup: "mac-family",
                capabilities: ["client_info_v3", "provision_v3", "headers_v3"]),
        ]
        let (catalog, key) = try makeSignedCatalog(
            servers: servers,
            generatedAt: now.addingTimeInterval(-10),
            expiresAt: now.addingTimeInterval(3_600))
        let verified = try XCTUnwrap(
            AnisetteCatalogVerifier.verify(
                catalog, trustedPublicKeys: ["test-root": key], now: now))
        let one = try XCTUnwrap(URL(string: "https://one.example.test"))
        let two = try XCTUnwrap(URL(string: "https://two.example.test"))
        XCTAssertTrue(verified.canReuseIdentity(from: one, to: two))

        let differentImplementation = [
            AnisetteCatalogPayload.Server(
                id: "one", url: "https://one.example.test", protocolVersion: "v3",
                adiImplementation: "mac-adi-v3", compatibilityGroup: "shared-family",
                capabilities: ["client_info_v3", "provision_v3", "headers_v3"]),
            AnisetteCatalogPayload.Server(
                id: "two", url: "https://two.example.test", protocolVersion: "v3",
                adiImplementation: "other-adi-v3", compatibilityGroup: "shared-family",
                capabilities: ["client_info_v3", "provision_v3", "headers_v3"]),
        ]
        let (differentCatalog, differentKey) = try makeSignedCatalog(
            servers: differentImplementation,
            generatedAt: now.addingTimeInterval(-10),
            expiresAt: now.addingTimeInterval(3_600))
        let verifiedDifferent = try XCTUnwrap(
            AnisetteCatalogVerifier.verify(
                differentCatalog, trustedPublicKeys: ["test-root": differentKey], now: now))
        XCTAssertFalse(verifiedDifferent.canReuseIdentity(from: one, to: two))

        XCTAssertFalse(
            AnisetteServerCatalog.canReuseIdentity(
                from: one, to: two,
                sourceCompatibilityGroup: nil,
                targetCompatibilityGroup: nil))
    }
}

extension AnisetteVerifiedCatalogTests {
    func testFailoverSelectsOnlyAValidRecordFromVerifiedCompatibilityFamily() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let servers = [
            AnisetteCatalogPayload.Server(
                id: "one", url: "https://one.example.test", protocolVersion: "v3",
                adiImplementation: "mac-adi-v3", compatibilityGroup: "mac-family",
                capabilities: ["client_info_v3", "provision_v3", "headers_v3"]),
            AnisetteCatalogPayload.Server(
                id: "two", url: "https://two.example.test", protocolVersion: "v3",
                adiImplementation: "mac-adi-v3", compatibilityGroup: "mac-family",
                capabilities: ["client_info_v3", "provision_v3", "headers_v3"]),
            AnisetteCatalogPayload.Server(
                id: "three", url: "https://three.example.test", protocolVersion: "v3",
                adiImplementation: "other-adi", compatibilityGroup: "mac-family",
                capabilities: ["client_info_v3", "provision_v3", "headers_v3"]),
        ]
        let (signed, key) = try makeSignedCatalog(
            servers: servers, generatedAt: now.addingTimeInterval(-10),
            expiresAt: now.addingTimeInterval(3_600))
        let verified = try XCTUnwrap(
            AnisetteCatalogVerifier.verify(
                signed, trustedPublicKeys: ["test-root": key], now: now))
        let record = AnisetteProvisioningRecord(
            identifierBase64: Data(repeating: 0x2A, count: 16).base64EncodedString(),
            adiPBBase64: Data([0x01, 0x02, 0x03]).base64EncodedString())
        let records = ["https://one.example.test": record]
        let target = try XCTUnwrap(URL(string: "https://two.example.test"))
        XCTAssertEqual(
            AnisetteIdentityRecordSelection.record(
                for: target, from: records, verifiedCatalog: verified), record)
        XCTAssertNil(
            AnisetteIdentityRecordSelection.record(
                for: try XCTUnwrap(URL(string: "https://three.example.test")),
                from: records, verifiedCatalog: verified))
        XCTAssertNil(
            AnisetteIdentityRecordSelection.record(
                for: target, from: records, verifiedCatalog: nil))
        XCTAssertNil(
            AnisetteIdentityRecordSelection.record(
                for: target,
                from: [
                    "https://one.example.test": AnisetteProvisioningRecord(
                        identifierBase64: "invalid", adiPBBase64: "AQ==")
                ],
                verifiedCatalog: verified))
    }

    func testVerifiedCatalogCacheExpiresAtSignedDeadline() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let (signed, key) = try makeSignedCatalog(
            generatedAt: now.addingTimeInterval(-10),
            expiresAt: now.addingTimeInterval(30))
        let verified = try XCTUnwrap(
            AnisetteCatalogVerifier.verify(
                signed, trustedPublicKeys: ["test-root": key], now: now))
        let cache = AnisetteVerifiedCatalogCache()
        await cache.store(verified)
        let beforeExpiry = await cache.value(now: now.addingTimeInterval(29))
        let atExpiry = await cache.value(now: now.addingTimeInterval(30))
        XCTAssertNotNil(beforeExpiry)
        XCTAssertNil(atExpiry)
    }
}

extension AnisetteVerifiedCatalogTests {
    func testEndpointManifestCacheNeverOutlivesSignedCatalog() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let cache = AnisetteEndpointManifestCache()
        let endpoint = try XCTUnwrap(URL(string: "https://anisette.example.test"))

        await cache.store([endpoint], now: now, validUntil: now.addingTimeInterval(30))
        let beforeExpiry = await cache.value(now: now.addingTimeInterval(29))
        let atExpiry = await cache.value(now: now.addingTimeInterval(30))
        let afterExpiry = await cache.value(now: now.addingTimeInterval(31))
        XCTAssertEqual(beforeExpiry, [endpoint])
        XCTAssertNil(atExpiry)
        XCTAssertNil(afterExpiry)
    }

    func testEndpointManifestCacheAlsoHonorsShorterLocalRefreshWindow() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let cache = AnisetteEndpointManifestCache()
        let endpoint = try XCTUnwrap(URL(string: "https://anisette.example.test"))

        await cache.store([endpoint], now: now, validUntil: now.addingTimeInterval(8 * 60 * 60))
        let beforeRefresh = await cache.value(now: now.addingTimeInterval(6 * 60 * 60 - 1))
        let atRefresh = await cache.value(now: now.addingTimeInterval(6 * 60 * 60))
        XCTAssertEqual(beforeRefresh, [endpoint])
        XCTAssertNil(atRefresh)
    }
}
