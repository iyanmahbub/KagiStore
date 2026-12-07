// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Storage
import SwiftData
import XCTest
@testable import KagiStore

@MainActor
final class FoundationTests: XCTestCase {
    func testPersistenceRoundTrip() throws {
        let persistence = try PersistenceController(inMemory: true)
        let context = persistence.container.mainContext
        let source = StoredRepoSource(name: "Example", url: URL(fileURLWithPath: "/example"))
        context.insert(source)
        try context.save()
        let results = try context.fetch(FetchDescriptor<StoredRepoSource>())
        XCTAssertEqual(results.map(\.name), ["Example"])
    }

    func testVaultRoundTripAndDeletion() async throws {
        let vault = KeychainVault(service: "test.\(UUID().uuidString)")
        let key = "credential"
        let secret = Data("secret".utf8)
        try await vault.save(secret, for: key)
        let stored = try await vault.data(for: key)
        XCTAssertEqual(stored, secret)
        try await vault.delete(key)
        let deleted = try await vault.data(for: key)
        XCTAssertNil(deleted)
    }
}
