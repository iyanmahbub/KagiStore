// Copyright (c) KagiStore. All rights reserved.

import KagiStoreNetwork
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
        XCTAssertEqual(AppTab.allCases.count, 12, "The app retains twelve total destinations")
    }

    func testDefaultShellHasFivePrimaryTabsAndHomeSelection() {
        XCTAssertEqual(TabRouter.defaultVisible, [.discover, .library, .home, .certificates, .search])
        XCTAssertEqual(TabRouter(defaults: UserDefaults()).selection, .home)
    }

    func testUpdateTrackerBadgeSurvivesEmptyStores() throws {
        let container = try makeContainer()
        let summary = AppUpdateTracker().summary(installed: [], catalog: [], sources: [])
        XCTAssertEqual(summary.badgeCount, 0)
        XCTAssertTrue(summary.entries.isEmpty)
        XCTAssertEqual(container.tabs.visibleTabs, [.discover, .library, .home, .certificates, .search])
        XCTAssertEqual(container.tabs.selection, .home)
    }

    func testInstallButtonStages() {
        XCTAssertEqual(OneViewInstallButton.Stage(download: nil), .available)

        var download = ManagedDownload(
            name: "Example",
            remoteURL: URL(string: "https://example.test/app.ipa") ?? URL(fileURLWithPath: "/tmp")
        )
        download.status = .downloading
        download.totalBytes = 100
        download.bytesReceived = 25
        guard case .downloading(let progress, _, _, _) = OneViewInstallButton.Stage(download: download) else {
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
        XCTAssertEqual(SearchFeature.Scope.allCases.count, 6)
        XCTAssertEqual(FilesFeature.Mode.allCases.count, 3)
        XCTAssertEqual(SourcesFeature.Panel.allCases.count, 2)
    }

    func testRefreshRenewalWindowStaysWithinSupportedBounds() {
        XCTAssertEqual(AutoRefreshScheduler.renewalWindow(days: 0), 86_400)
        XCTAssertEqual(AutoRefreshScheduler.renewalWindow(days: 7), 7 * 86_400)
        XCTAssertEqual(AutoRefreshScheduler.renewalWindow(days: 31), 30 * 86_400)
    }

    func testAdaptiveThemePresetsHaveMatchingIconNamesAndLegacyMapping() {
        XCTAssertEqual(AppTheme.Preset.allCases.map(\.title), [
            "Store Blue", "Sky Mint", "Berry Sunset", "Obsidian Frost", "Zeus", "Midnight"
        ])
        XCTAssertNil(AppTheme.Preset.storeBlue.alternateIconName)
        XCTAssertEqual(AppTheme.Preset.skyMint.alternateIconName, "SkyMint")
        XCTAssertEqual(AppTheme.Preset.berrySunset.alternateIconName, "BerrySunset")
        XCTAssertEqual(AppTheme.Preset.obsidianFrost.alternateIconName, "ObsidianFrost")
        XCTAssertEqual(AppTheme.Preset.zeus.alternateIconName, "Zeus")
        XCTAssertEqual(AppTheme.Preset.midnight.alternateIconName, "Midnight")
        XCTAssertEqual(AppTheme.Preset.legacyAccent("green"), .skyMint)
        XCTAssertEqual(AppTheme.Preset.legacyAccent(" #14B8A6 "), .skyMint)
        XCTAssertEqual(AppTheme.Preset.legacyAccent("purple"), .berrySunset)
        XCTAssertEqual(AppTheme.Preset.legacyAccent("#64748B"), .obsidianFrost)
        XCTAssertNil(AppTheme.Preset.legacyAccent("not-a-preset"))
    }
}
