//
//  PairingStoreRecoveryTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
import KagiStoreKit
@testable import KagiStore

@MainActor
final class PairingStoreRecoveryTests: XCTestCase {
    func testCorruptKeychainPairingDataIsReportedWithoutBlockingRecovery() async throws {
        let vault = InMemoryCredentialVault()
        try vault.store(
            Data("not-json".utf8),
            forKey: CertificateVaultKeys.pairingRecords)
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "pairing-restore-\(UUID().uuidString)",
                isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PairingStore(
            fileURL: directory.appendingPathComponent("pairing.json"), vault: vault)

        await store.reload()

        XCTAssertTrue(store.records.isEmpty)
        XCTAssertTrue(store.errorMessage?.contains("unreadable") == true)
    }

    func testEmptyVaultLoadsAsFreshInstall() async {
        let store = PairingStore(vault: InMemoryCredentialVault())
        await store.reload()
        XCTAssertTrue(store.records.isEmpty)
        XCTAssertNil(store.errorMessage)
    }
}
