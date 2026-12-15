// Copyright (c) KagiStore. All rights reserved.

import Foundation
import XCTest
@testable import Storage

private actor MemoryTokenVault: SecretVaulting {
    private var values: [String: Data] = [:]
    func save(_ data: Data, for key: String) async throws { values[key] = data }
    func data(for key: String) async throws -> Data? { values[key] }
    func delete(_ key: String) async throws { values[key] = nil }
}

final class GitHubTokenRegistryTests: XCTestCase {
    func testNamedTokenCRUDDefaultAndPerAppOverride() async throws {
        let fixture = try RegistryFixture()
        defer { fixture.remove() }
        let registry = GitHubTokenRegistry(vault: fixture.vault, defaults: fixture.defaults, metadataKey: fixture.key)
        let first = try await registry.add(name: "Work", token: "ghp-work")
        let second = try await registry.add(name: "Personal", token: "ghp-personal")
        let initialDefault = await registry.defaultTokenID()
        XCTAssertEqual(initialDefault, first.id)
        try await registry.setDefault(second.id)
        let appID = UUID()
        try await registry.setOverride(first.id, for: appID)
        let appToken = try await registry.token(for: appID)
        let globalToken = try await registry.token()
        XCTAssertEqual(appToken, "ghp-work")
        XCTAssertEqual(globalToken, "ghp-personal")

        try await registry.replace(id: first.id, name: "Work Rotated", token: "ghp-work-new")
        let replacedToken = try await registry.token(for: appID)
        let renamed = await registry.tokens().first(where: { $0.id == first.id })?.name
        XCTAssertEqual(replacedToken, "ghp-work-new")
        XCTAssertEqual(renamed, "Work Rotated")
        try await registry.delete(id: second.id)
        let remainingDefault = await registry.defaultTokenID()
        let remainingTokens = await registry.tokens().map(\.id)
        XCTAssertEqual(remainingDefault, first.id)
        XCTAssertEqual(remainingTokens, [first.id])
    }

    func testDeletingReferencedTokenRequiresAndAppliesReplacement() async throws {
        let fixture = try RegistryFixture()
        defer { fixture.remove() }
        let registry = GitHubTokenRegistry(vault: fixture.vault, defaults: fixture.defaults, metadataKey: fixture.key)
        let oldToken = try await registry.add(name: "Old", token: "old-value")
        let replacement = try await registry.add(name: "Replacement", token: "new-value")
        let appID = UUID()
        try await registry.setOverride(oldToken.id, for: appID)

        do {
            try await registry.delete(id: oldToken.id)
            XCTFail("A referenced token must not be deleted without a replacement.")
        } catch let error as GitHubTokenRegistryError {
            guard case .replacementRequired(let apps) = error else {
                XCTFail("Unexpected registry error: \(error)")
                return
            }
            XCTAssertEqual(apps, [appID])
        }

        try await registry.delete(id: oldToken.id, replacingWith: replacement.id)
        let override = await registry.tokenIDOverride(for: appID)
        let appToken = try await registry.token(for: appID)
        let deletedSecret = try await fixture.vault.data(
            for: "github.personal-access-token.\(oldToken.id.uuidString)"
        )
        XCTAssertEqual(override, replacement.id)
        XCTAssertEqual(appToken, "new-value")
        XCTAssertNil(deletedSecret)
    }
}

private struct RegistryFixture {
    let suite: String
    let key: String
    let defaults: UserDefaults
    let vault = MemoryTokenVault()

    init() throws {
        suite = "github-token-tests.\(UUID().uuidString)"
        key = "registry.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { throw CocoaError(.fileReadUnknown) }
        self.defaults = defaults
    }

    func remove() { defaults.removePersistentDomain(forName: suite) }
}
