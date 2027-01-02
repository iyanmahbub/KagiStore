//
//  AutomationPolicyTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
@testable import KagiStoreKit

final class AutomationPolicyTests: XCTestCase {
    func testFirstLoadCreatesBoundedDefaultRules() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("automation-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = AutomationStore(fileURL: root.appendingPathComponent("state.json"))
        try store.load()
        XCTAssertEqual(store.rules.count, 3)
        XCTAssertTrue(store.rules.contains { $0.action == .refreshProfiles && $0.isEnabled })
        XCTAssertTrue(
            store.rules.contains {
                $0.action == .refreshDueSources && $0.trigger == .sourceRefreshDue && $0.isEnabled
            })
        XCTAssertTrue(store.rules.contains { $0.action == .refreshApps && !$0.isEnabled })
    }

    func testQueueDeduplicatesTheSameRuleAndAction() throws {
        let store = try makeStore()
        let rule = try XCTUnwrap(store.rules.first { $0.action == .refreshProfiles })
        let first = try XCTUnwrap(store.enqueue(rule: rule))
        let second = try XCTUnwrap(store.enqueue(rule: rule))
        XCTAssertEqual(first, second)
        XCTAssertEqual(store.jobs.count, 1)
    }

    func testOnlyOneRefreshJobCanBeClaimedAtATime() throws {
        let store = try makeStore()
        let rule = try XCTUnwrap(store.rules.first { $0.action == .refreshProfiles })
        _ = try store.enqueue(rule: rule)
        let claimed = try XCTUnwrap(store.claimNext())
        XCTAssertEqual(claimed.state, .running)
        XCTAssertNil(try store.claimNext())
    }

    func testRetryUsesBoundedExponentialBackoff() throws {
        let store = try makeStore()
        let rule = try XCTUnwrap(store.rules.first { $0.action == .refreshProfiles })
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let id = try XCTUnwrap(store.enqueue(rule: rule, now: now))
        let job = try XCTUnwrap(store.claimNext(now: now))
        try store.finish(
            jobID: id, rule: rule, succeeded: false,
            detail: "Temporary network failure.", now: now, retryable: true)
        let waiting = try XCTUnwrap(store.jobs.first)
        XCTAssertEqual(waiting.state, .retryWaiting)
        XCTAssertEqual(waiting.nextAttemptAt, now.addingTimeInterval(60))
        XCTAssertNil(try store.claimNext(now: now.addingTimeInterval(59)))
        XCTAssertNotNil(try store.claimNext(now: now.addingTimeInterval(60)))
        XCTAssertEqual(job.attempt, 1)
    }

    func testInterruptedRunningJobIsRecoveredAfterReload() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("automation-recovery-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("state.json")
        let store = AutomationStore(fileURL: file)
        try store.load()
        let rule = try XCTUnwrap(store.rules.first { $0.action == .refreshProfiles })
        _ = try store.enqueue(rule: rule)
        _ = try XCTUnwrap(store.claimNext())
        let recovered = AutomationStore(fileURL: file)
        try recovered.load(now: Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertEqual(recovered.jobs.first?.state, .retryWaiting)
    }

    func testCancellationIsPersistedAndDoesNotScheduleRetry() throws {
        let store = try makeStore()
        let rule = try XCTUnwrap(store.rules.first { $0.action == .refreshProfiles })
        let id = try XCTUnwrap(store.enqueue(rule: rule))
        _ = try XCTUnwrap(store.claimNext())
        try store.finish(
            jobID: id, rule: rule, succeeded: false,
            detail: "Cancelled by user.", retryable: true, cancelled: true)
        XCTAssertTrue(store.jobs.isEmpty)
        XCTAssertEqual(store.history.last?.outcome, .cancelled)
    }

    func testManualRefreshUsesOneShotPersistedRule() throws {
        let store = try makeStore()
        let jobID = try store.enqueueManual(action: .refreshSources, name: "Shortcut refresh")
        let job = try XCTUnwrap(store.jobs.first { $0.id == jobID })
        let rule = try XCTUnwrap(store.rules.first { $0.id == job.ruleID })
        XCTAssertFalse(rule.isEnabled)
        XCTAssertTrue(rule.name.hasPrefix("Manual:"))
        let claimed = try XCTUnwrap(store.claimNext())
        try store.finish(
            jobID: claimed.id, rule: rule, succeeded: true,
            detail: "Source refresh completed.")
        try store.removeRule(rule.id)
        XCTAssertFalse(store.rules.contains { $0.id == rule.id })
        XCTAssertEqual(store.history.last?.outcome, .succeeded)
    }

    func testUserActionFailureIsPersistedWithoutAutomaticRetry() throws {
        let store = try makeStore()
        let id = try store.enqueueManual(action: .refreshProfiles, name: "Account refresh")
        let job = try XCTUnwrap(store.claimNext())
        let rule = try XCTUnwrap(store.rules.first { $0.id == job.ruleID })
        try store.finish(
            jobID: id, rule: rule, succeeded: false,
            detail: "Apple sign-in required.", retryable: false,
            requiresUserAction: true, requiresSignIn: true)
        XCTAssertTrue(store.jobs.isEmpty)
        XCTAssertEqual(store.history.last?.requiresUserAction, true)
        XCTAssertEqual(store.history.last?.requiresSignIn, true)
        XCTAssertEqual(store.history.last?.outcome, .failed)
    }

    func testUserRuleIsPersisted() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("automation-rule-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("state.json")
        let store = AutomationStore(fileURL: file)
        try store.load()
        let custom = AutomationRule(
            name: "Morning source refresh", trigger: .appLaunch,
            action: .refreshSources, minimumInterval: 12 * 60 * 60)
        try store.upsert(custom)
        let reopened = AutomationStore(fileURL: file)
        try reopened.load()
        XCTAssertTrue(reopened.rules.contains(custom))
    }

    private func makeStore() throws -> AutomationStore {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("automation-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let store = AutomationStore(fileURL: root.appendingPathComponent("state.json"))
        try store.load()
        return store
    }
}

final class WebDAVPathPolicyTests: XCTestCase {
    func testAcceptsSafeNestedPaths() {
        XCTAssertEqual(
            LocalWebDAVServer.safePathComponents(for: "/packages/Reader.ipa"),
            ["packages", "Reader.ipa"])
        XCTAssertEqual(LocalWebDAVServer.safePathComponents(for: "/"), [])
    }

    func testRejectsTraversalAndEncodedTraversal() {
        XCTAssertNil(LocalWebDAVServer.safePathComponents("/../outside"))
        XCTAssertNil(LocalWebDAVServer.safePathComponents("/%2e%2e/outside"))
        XCTAssertNil(LocalWebDAVServer.safePathComponents("/folder/%2E%2E/private"))
    }

    func testRejectsBackslashNullAndAbsoluteURL() {
        XCTAssertNil(LocalWebDAVServer.safePathComponents("/folder\\secret"))
        XCTAssertNil(LocalWebDAVServer.safePathComponents("/folder%00secret"))
        XCTAssertNil(LocalWebDAVServer.safePathComponents("https://example.com/file"))
    }

    func testRejectsOversizedComponentsAndDepth() {
        XCTAssertNil(LocalWebDAVServer.safePathComponents("/" + String(repeating: "a", count: 256)))
        XCTAssertNil(LocalWebDAVServer.safePathComponents("/" + Array(repeating: "folder", count: 65).joined(separator: "/")))
    }

    func testWebDAVUploadAndInboxQuotasAreBounded() {
        XCTAssertEqual(LocalWebDAVServer.maximumUploadBytes, 8_589_934_592)
        XCTAssertEqual(LocalWebDAVServer.maximumInboxBytes, 17_179_869_184)
        XCTAssertEqual(LocalWebDAVServer.maximumConnections, 8)
        XCTAssertEqual(LocalWebDAVServer.maximumLocks, 128)
    }
}
