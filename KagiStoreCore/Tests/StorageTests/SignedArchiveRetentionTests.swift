// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Storage
import XCTest

final class SignedArchiveRetentionTests: XCTestCase {
    func testKeepLatestOneMarksOnlySupersededSignedRecords() {
        let items = artifacts(count: 4)
        let pruned = SignedArchiveRetentionPlanner.recordsToPrune(from: items, policy: .keepLatest1)
        XCTAssertEqual(Set(pruned.map(\.recordID)), Set(items.dropFirst().map(\.recordID)))
    }

    func testKeepLatestThreeAndKeepAll() {
        let items = artifacts(count: 5)
        let pruned = SignedArchiveRetentionPlanner.recordsToPrune(from: items, policy: .keepLatest3)
        XCTAssertEqual(Set(pruned.map(\.recordID)), Set(items.dropFirst(3).map(\.recordID)))
        XCTAssertTrue(SignedArchiveRetentionPlanner.recordsToPrune(from: items, policy: .keepAll).isEmpty)
    }

    func testCloneArchivesHaveIndependentRetentionGroups() {
        let now = Date(timeIntervalSince1970: 1_000)
        let items = [
            artifact("com.example.app", at: now),
            artifact("com.example.app", at: now.addingTimeInterval(-1)),
            artifact("com.example.app.clone.work", at: now),
            artifact("com.example.app.clone.work", at: now.addingTimeInterval(-1))
        ]
        let pruned = SignedArchiveRetentionPlanner.recordsToPrune(from: items, policy: .keepLatest1)
        XCTAssertEqual(Set(pruned.map(\.recordID)), Set([items[1].recordID, items[3].recordID]))
    }

    func testActivePinnedAndJobReferencedRecordsAreProtected() {
        let now = Date(timeIntervalSince1970: 1_000)
        let items = [
            artifact("com.example.app", at: now),
            artifact("com.example.app", at: now.addingTimeInterval(-1), isActiveOrPinned: true),
            artifact("com.example.app", at: now.addingTimeInterval(-2), isReferencedByActiveJob: true),
            artifact("com.example.app", at: now.addingTimeInterval(-3))
        ]
        let pruned = SignedArchiveRetentionPlanner.recordsToPrune(from: items, policy: .keepLatest1)
        XCTAssertEqual(pruned.map(\.recordID), [items[3].recordID])
    }

    func testOnlySignedFilesAreConsideredAndSoleArtifactSurvives() {
        let signed = artifact("com.example.app", at: Date())
        let unsigned = SignedArchiveRetentionArtifact(
            recordID: UUID(),
            originKind: "imported",
            bundleIdentifier: "com.example.app",
            addedAt: Date(timeIntervalSince1970: 0),
            archiveURL: URL(fileURLWithPath: "/tmp/unsigned.ipa")
        )
        XCTAssertTrue(SignedArchiveRetentionPlanner.recordsToPrune(from: [signed], policy: .keepLatest1).isEmpty)
        XCTAssertTrue(
            SignedArchiveRetentionPlanner.recordsToPrune(from: [signed, unsigned], policy: .keepLatest1).isEmpty
        )
    }

    func testPortableSettingsDiffIncludesOnlyPersistedChangedKeysSortedByName() {
        let changes = PortableSettingsDiff.differences(
            persisted: ["z.key": "changed", "a.key": "also changed", "same.key": "default", "not.registered": "value"],
            registeredDefaults: ["z.key": "default", "a.key": "default", "same.key": "default"]
        )
        XCTAssertEqual(changes, [
            PortableSettingDifference(key: "a.key", value: "also changed"),
            PortableSettingDifference(key: "z.key", value: "changed")
        ])
    }

    func testPortableRedactorCountsEmailsSerialsTeamsAndUDIDsExactly() {
        let input = [
            #"accountEmail: "user@example.com""#,
            #"certificateSerialNumber: "ABCDEF0123456789""#,
            #"defaultSigningTeamID: "ABCDE12345""#,
            #"deviceUDID: "0123456789ABCDEF0123456789ABCDEF01234567""#
        ].joined(separator: "; ")
        let result = PortableExportRedactor.redact(input)
        XCTAssertEqual(result.maskedValueCount, 4)
        XCTAssertFalse(result.text.contains("user@example.com"))
        XCTAssertFalse(result.text.contains("ABCDEF0123456789"))
        XCTAssertFalse(result.text.contains("ABCDE12345"))
        XCTAssertFalse(result.text.contains("0123456789ABCDEF0123456789ABCDEF01234567"))
    }

    private func artifacts(count: Int) -> [SignedArchiveRetentionArtifact] {
        let now = Date(timeIntervalSince1970: 1_000)
        return (0..<count).map { index in
            artifact("com.example.app", at: now.addingTimeInterval(TimeInterval(-index)))
        }
    }

    private func artifact(
        _ bundleIdentifier: String,
        at date: Date,
        isActiveOrPinned: Bool = false,
        isReferencedByActiveJob: Bool = false
    ) -> SignedArchiveRetentionArtifact {
        SignedArchiveRetentionArtifact(
            recordID: UUID(),
            originKind: "signed",
            bundleIdentifier: bundleIdentifier,
            addedAt: date,
            archiveURL: URL(fileURLWithPath: "/tmp/\(UUID().uuidString).ipa"),
            isActiveOrPinned: isActiveOrPinned,
            isReferencedByActiveJob: isReferencedByActiveJob
        )
    }
}
