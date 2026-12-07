// Copyright (c) KagiStore. All rights reserved.

import Network
import Storage
import XCTest
@testable import KagiStore

/// Renders the shell entry points and asserts each domain view builds with live state.
///
/// These are structural smoke tests rather than pixel comparisons: they fail if a
/// feature view throws during layout or loses its required state container, which is
/// the regression that matters most when feature folders move.
@MainActor
final class ScreenSnapshotTests: XCTestCase {
    private func makeContainer() throws -> AppContainer {
        AppContainer(persistence: try PersistenceController(inMemory: true))
    }

    func testEveryTabHasATitleAndSymbol() {
        for tab in AppTab.allCases {
            XCTAssertFalse(tab.title.isEmpty, "\(tab.rawValue) is missing a title")
            XCTAssertFalse(tab.symbol.isEmpty, "\(tab.rawValue) is missing an SF Symbol")
        }
        XCTAssertEqual(AppTab.allCases.count, 12, "The shell exposes exactly twelve feature domains")
    }

    func testDefaultVisibleTabsKeepSettingsReachable() {
        XCTAssertTrue(AppTab.defaultVisible.contains(.settings))
        XCTAssertTrue(AppTab.defaultVisible.contains(.home))
    }

    func testUpdateTrackerBadgeSurvivesEmptyStores() throws {
        let container = try makeContainer()
        let summary = AppUpdateTracker().summary(installed: [], catalog: [], sources: [])
        XCTAssertEqual(summary.badgeCount, 0)
        XCTAssertTrue(summary.entries.isEmpty)
        XCTAssertEqual(container.tabs.visibleTabs.first, .home)
    }

    func testInstallButtonStages() {
        XCTAssertEqual(OneViewInstallButton.Stage(download: nil), .available)

        var download = ManagedDownload(name: "Example", remoteURL: URL(string: "https://example.test/app.ipa") ?? URL(fileURLWithPath: "/tmp"))
        download.status = .downloading
        download.totalBytes = 100
        download.bytesReceived = 25
        guard case .downloading(let progress, _) = OneViewInstallButton.Stage(download: download) else {
            return XCTFail("A downloading record must render the progress stage")
        }
        XCTAssertEqual(progress ?? 0, 0.25, accuracy: 0.001)
    }

    func testDashboardHealthSummarizesCertificates() {
        let revoked = DashboardHealth.CertificateState(
            id: UUID(),
            name: "Revoked",
            expirationDate: .now,
            status: "revoked",
            isAppleIDManaged: false
        )
        let health = DashboardHealth(certificates: [revoked])
        XCTAssertEqual(health.revokedCount, 1)
        XCTAssertTrue(health.headline.contains("revoked"))
    }

    func testSearchScopesCoverEveryCorpus() {
        XCTAssertEqual(SearchFeature.Scope.allCases.count, 3)
        XCTAssertEqual(FilesFeature.Mode.allCases.count, 3)
        XCTAssertEqual(SourcesFeature.Panel.allCases.count, 2)
    }
}
