//
//  BootstrapProgressStoreTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

final class BootstrapProgressStoreTests: XCTestCase {
    private var defaults: UserDefaults!
    private var store: BootstrapProgressStore!
    private var suiteName: String!

    override func setUp() {
        super.setUp()
        suiteName = "BootstrapProgressStoreTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        store = BootstrapProgressStore(defaults: defaults)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        store = nil
        defaults = nil
        super.tearDown()
    }

    func testStartCreatesOneDurableCheckpointAndRepeatedStartResumesIt() throws {
        XCTAssertNil(try store.currentState())
        XCTAssertEqual(try store.startIfNeeded(), .install)
        XCTAssertEqual(try store.currentState(), .install)
        XCTAssertEqual(try store.advance(to: .initialize), .initialize)

        let relaunchedStore = BootstrapProgressStore(defaults: defaults)
        XCTAssertEqual(try relaunchedStore.startIfNeeded(), .initialize)
    }

    func testInstalledAppCanBeginAtInitializationAndCannotSkipToValidation() throws {
        XCTAssertThrowsError(try store.startIfNeeded(initialState: .validate)) { error in
            XCTAssertEqual(error as? BootstrapProgressStore.StoreError, .invalidInitialState(.validate))
        }
        XCTAssertNil(try store.currentState())
        XCTAssertEqual(try store.startIfNeeded(initialState: .initialize), .initialize)
        XCTAssertEqual(try store.advance(to: .validate), .validate)
    }

    func testOnlyLegalTransitionsCanBePersisted() throws {
        _ = try store.startIfNeeded()

        XCTAssertThrowsError(try store.advance(to: .validate)) { error in
            XCTAssertEqual(
                error as? BootstrapProgressStore.StoreError,
                .illegalTransition(from: .install, to: .validate)
            )
        }
        XCTAssertEqual(try store.currentState(), .install)

        XCTAssertEqual(try store.advance(to: .initialize), .initialize)
        XCTAssertEqual(try store.advance(to: .validate), .validate)
    }

    func testCheckpointCannotBeClearedBeforeRemovalCompletes() throws {
        _ = try store.startIfNeeded()
        XCTAssertThrowsError(try store.clearAfterRemoval()) { error in
            XCTAssertEqual(
                error as? BootstrapProgressStore.StoreError,
                .removalNotValidated
            )
        }
        XCTAssertEqual(try store.currentState(), .install)
    }

    func testRemovalCanClearOnlyTheCompletedRemovalCheckpoint() throws {
        _ = try store.startIfNeeded()
        _ = try store.advance(to: .initialize)
        _ = try store.advance(to: .validate)
        _ = try store.advance(to: .remove)

        try store.clearAfterRemoval()
        XCTAssertNil(try store.currentState())
    }

    func testCorruptCheckpointFailsClosedInsteadOfRestarting() throws {
        defaults.set(Data([0x00, 0x01, 0x02]), forKey: "kagistore.bootstrap.checkpoint")

        XCTAssertThrowsError(try store.startIfNeeded()) { error in
            XCTAssertEqual(error as? BootstrapProgressStore.StoreError, .corruptCheckpoint)
        }
        XCTAssertEqual(defaults.data(forKey: "kagistore.bootstrap.checkpoint"), Data([0x00, 0x01, 0x02]))
    }

    func testUnknownCheckpointSchemaIsNotSilentlyRewritten() throws {
        let futureCheckpoint = Data(
            #"{"schema":99,"state":"install","updatedAt":0}"#.utf8
        )
        defaults.set(futureCheckpoint, forKey: "kagistore.bootstrap.checkpoint")

        XCTAssertThrowsError(try store.currentState()) { error in
            XCTAssertEqual(
                error as? BootstrapProgressStore.StoreError,
                .unsupportedSchema(99)
            )
        }
        XCTAssertEqual(defaults.data(forKey: "kagistore.bootstrap.checkpoint"), futureCheckpoint)
    }
}
