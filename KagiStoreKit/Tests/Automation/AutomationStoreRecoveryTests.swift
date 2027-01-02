//
//  AutomationStoreRecoveryTests.swift
//  KagiStoreKit
//
//  Copyright © 2027 KagiStore. All rights reserved.
//

import Foundation
import XCTest
@testable import KagiStoreKit

final class AutomationStoreRecoveryTests: XCTestCase {
    func testLoadCanBeRetriedAfterTransientParentDirectoryFailure() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AutomationStoreRecovery-\(UUID().uuidString)")
        let fileURL = root.appendingPathComponent("state.json")
        try Data("not a directory".utf8).write(to: root)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = AutomationStore(fileURL: fileURL)
        XCTAssertThrowsError(try store.load())

        try FileManager.default.removeItem(at: root)
        try store.load()

        XCTAssertFalse(store.rules.isEmpty)
        XCTAssertNil(store.persistenceError)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))
    }

    func testUpsertRejectsMutatedInvalidRuleWithoutChangingStoredRules() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AutomationStoreValidation-\\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }

        let store = AutomationStore(fileURL: root.appendingPathComponent("state.json"))
        try store.load()
        let before = store.rules
        var invalid = try XCTUnwrap(before.first)
        invalid.name = "   "
        XCTAssertThrowsError(try store.upsert(invalid))
        XCTAssertEqual(store.rules, before)
    }

    func testFailedRuleWriteRollsBackInMemoryState() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AutomationStoreTransaction-\(UUID().uuidString)")
        let fileURL = root.appendingPathComponent("state.json")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = AutomationStore(fileURL: fileURL)
        try store.load()
        let rule = try XCTUnwrap(store.rules.first)
        XCTAssertTrue(rule.isEnabled)

        try FileManager.default.removeItem(at: root)
        try Data("blocks-directory-creation".utf8).write(to: root)

        XCTAssertThrowsError(try store.setEnabled(false, for: rule.id))
        XCTAssertEqual(store.rules.first(where: { $0.id == rule.id })?.isEnabled, true)
        XCTAssertEqual(store.persistenceError, .persistenceFailed)
    }
}
