//
//  SettingsPersistenceTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
import KagiStoreKit
@testable import KagiStore

@MainActor
final class SettingsPersistenceTests: XCTestCase {
    private enum Failure: Error { case write }

    private struct FailingStore: ConfigurationStore {
        func load() throws -> StoreConfiguration { .default }
        func save(_ configuration: StoreConfiguration) throws { throw Failure.write }
    }

    func testSaveFailureIsObservableAndDoesNotLogPreferenceAsSaved() {
        let store = SettingsStore(
            configuration: .default,
            configurationStore: FailingStore())

        store.automaticallySignPackages = true

        XCTAssertTrue(store.configuration.automaticallySignPackages)
        XCTAssertNotNil(store.persistenceError)
    }

    func testLoadFailureCanBeSurfacedDuringComposition() {
        let store = SettingsStore(
            configuration: .default,
            configurationStore: FailingStore(),
            initialPersistenceError: "Configuration was unreadable")

        XCTAssertEqual(store.persistenceError, "Configuration was unreadable")
    }
}
