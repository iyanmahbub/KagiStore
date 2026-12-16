// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Storage
import XCTest

final class HomeDashboardSupportTests: XCTestCase {
    func testExpiringAppsIncludeThreeDayBoundaryAndPrioritizeRevokedCertificates() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let revokedCertificateID = UUID()
        let revokedApp = HomeExpiringAppCandidate(
            id: UUID(),
            name: "Revoked",
            expirationDate: now.addingTimeInterval(90_000),
            certificateID: revokedCertificateID
        )
        let boundaryApp = HomeExpiringAppCandidate(
            id: UUID(),
            name: "Boundary",
            expirationDate: now.addingTimeInterval(HomeExpiringApps.expirationWindow),
            certificateID: nil
        )
        let nearerExpiry = HomeExpiringAppCandidate(
            id: UUID(),
            name: "Nearer",
            expirationDate: now.addingTimeInterval(24 * 60 * 60),
            certificateID: nil
        )
        let outsideWindow = HomeExpiringAppCandidate(
            id: UUID(),
            name: "Outside",
            expirationDate: now.addingTimeInterval(HomeExpiringApps.expirationWindow + 1),
            certificateID: nil
        )

        let result = HomeExpiringApps.filter(
            [outsideWindow, boundaryApp, nearerExpiry, revokedApp],
            revokedCertificateIDs: [revokedCertificateID],
            asOf: now
        )

        XCTAssertEqual(result.map(\.id), [revokedApp.id, nearerExpiry.id, boundaryApp.id])
        XCTAssertTrue(result.first?.isRevoked == true)
    }

    func testActivityTimelineKeepsRecentTimestampedEvents() async throws {
        let suiteName = "home.timeline.\(UUID().uuidString)"
        let logger = KagiLogger(subsystem: suiteName, capacity: 2, defaultsSuiteName: suiteName)
        await logger.record(.sourceRefreshCompleted)
        await logger.record(.automaticRenewalFailed)
        await logger.record(.installationCompleted)

        let entries = await logger.timelineSnapshot(limit: 2)
        let tail = await logger.snapshot(limit: 1)
        let timestampedTail = await logger.timestampedSnapshot(limit: 1).joined(separator: "\n")
        let log = await logger.timestampedSnapshot().joined(separator: "\n")

        XCTAssertEqual(tail, ["installationCompleted"])
        XCTAssertTrue(timestampedTail.contains("installationCompleted"))
        XCTAssertFalse(timestampedTail.contains("automaticRenewalFailed"))
        XCTAssertEqual(entries.map(\.event), [.installationCompleted, .automaticRenewalFailed])
        XCTAssertEqual(entries.first?.status, .success)
        XCTAssertFalse(log.contains("sourceRefreshCompleted"))
        let restoredLogger = KagiLogger(subsystem: suiteName, capacity: 2, defaultsSuiteName: suiteName)
        let restoredEvents = await restoredLogger.snapshot()
        XCTAssertEqual(restoredEvents, ["automaticRenewalFailed", "installationCompleted"])
    }

    func testDashboardLayoutPersistsOrderAndVisibility() throws {
        var layout = HomeDashboardLayout.default
        layout.move(from: IndexSet(integer: 0), toOffset: 3)
        layout.setVisible(false, for: .toolbox)

        let restored = HomeDashboardLayout.decode(try XCTUnwrap(layout.encoded()))

        XCTAssertEqual(restored.order.first, .expiringSoon)
        XCTAssertFalse(restored.visibleModules.contains(.toolbox))
        XCTAssertEqual(restored.visibleModules.count, HomeDashboardModule.allCases.count - 1)
    }

    func testDashboardLayoutNormalizesDuplicatesAndKeepsOneVisibleModule() {
        var layout = HomeDashboardLayout(order: [.storage, .storage], hidden: Set(HomeDashboardModule.allCases))

        XCTAssertEqual(layout.order.count, HomeDashboardModule.allCases.count)
        XCTAssertEqual(layout.visibleModules.count, 1)
        layout.setVisible(false, for: layout.visibleModules[0])
        XCTAssertEqual(layout.visibleModules.count, 1)
    }

    func testFreeUpSpacePreservesActiveQueuePaths() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("KagiSafeCleanup-\(UUID().uuidString)", isDirectory: true)
        let activeFolder = root.appendingPathComponent("active", isDirectory: true)
        let disposable = root.appendingPathComponent("old.cache")
        let active = activeFolder.appendingPathComponent("queued.ipa")
        try FileManager.default.createDirectory(at: activeFolder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data([1]).write(to: disposable)
        try Data([2]).write(to: active)

        try StorageCleaner.clearContents(at: root, protecting: [active])

        XCTAssertFalse(FileManager.default.fileExists(atPath: disposable.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: active.path))
    }

    func testStorageBreakdownMeasuresFilesAndSkipsSymlinks() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("KagiHomeStorage-\(UUID().uuidString)", isDirectory: true)
        let signed = root.appendingPathComponent("Signed", isDirectory: true)
        let downloads = root.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: signed, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let outside = root.appendingPathComponent("outside.ipa")
        try Data(repeating: 1, count: 17).write(to: signed.appendingPathComponent("one.ipa"))
        try Data(repeating: 2, count: 29).write(to: downloads.appendingPathComponent("two.ipa"))
        try Data(repeating: 3, count: 31).write(to: outside)
        try FileManager.default.createSymbolicLink(
            at: downloads.appendingPathComponent("linked.ipa"),
            withDestinationURL: outside
        )

        let measured = HomeStorageBreakdown.measure(directories: [
            .signedArchives: signed,
            .downloadedArchives: downloads
        ])

        XCTAssertEqual(measured.bytes(for: .signedArchives), 17)
        XCTAssertEqual(measured.bytes(for: .downloadedArchives), 29)
        XCTAssertEqual(measured.totalBytes, 46)
    }
}
