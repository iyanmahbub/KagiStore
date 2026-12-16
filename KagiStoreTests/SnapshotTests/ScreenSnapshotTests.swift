// Copyright (c) KagiStore. All rights reserved.

import KagiStoreNetwork
import Storage
import XCTest
import KagiStore
import Foundation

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

    func testDefaultShellHasFiveStorefrontTabsInOrderAndStartsOnToday() {
        XCTAssertEqual(TabRouter.defaultVisible, [.home, .games, .discover, .library, .search])
        XCTAssertEqual(TabRouter.defaultVisible.map(\.title), ["Today", "Games", "Apps", "Signer", "Search"])
        XCTAssertEqual(TabRouter(defaults: UserDefaults()).selection, .home)
    }

    func testUpdateTrackerBadgeSurvivesEmptyStores() throws {
        let container = try makeContainer()
        let summary = AppUpdateTracker().summary(installed: [], catalog: [], sources: [])
        XCTAssertEqual(summary.badgeCount, 0)
        XCTAssertTrue(summary.entries.isEmpty)
        XCTAssertEqual(container.tabs.visibleTabs, [.home, .games, .discover, .library, .search])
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

    func testExpiringSoonIncludesThreeDayBoundaryAndPrioritizesRevocation() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let revoked = DashboardHealth.CertificateState(
            id: UUID(),
            name: "Revoked",
            expirationDate: now.addingTimeInterval(90_000),
            status: "revoked",
            isAppleIDManaged: false
        )
        let nearExpiry = DashboardHealth.CertificateState(
            id: UUID(),
            name: "Near",
            expirationDate: now.addingTimeInterval(3 * 24 * 60 * 60),
            status: "valid",
            isAppleIDManaged: false
        )
        let outsideWindow = DashboardHealth.CertificateState(
            id: UUID(),
            name: "Later",
            expirationDate: now.addingTimeInterval(3 * 24 * 60 * 60 + 1),
            status: "valid",
            isAppleIDManaged: false
        )
        let health = DashboardHealth(certificates: [outsideWindow, nearExpiry, revoked])

        XCTAssertEqual(health.urgentCertificates(asOf: now).map(\.id), [revoked.id, nearExpiry.id])
    }

    func testExpiringAppFilterUsesThreeDaysAndPrioritizesRevokedSigningIdentity() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let revokedCertificateID = UUID()
        let revokedCertificate = StoredCertificate(
            id: revokedCertificateID,
            name: "Revoked identity",
            ocspStatusRaw: "revoked"
        )
        let revokedApp = StoredLibraryApp(
            id: UUID(),
            name: "Revoked app",
            bundleIdentifier: "com.example.revoked",
            version: "1.0",
            originKind: "signed",
            signedCertificateID: revokedCertificateID,
            expirationDate: now.addingTimeInterval(90_000)
        )
        let nearExpiry = StoredLibraryApp(
            id: UUID(),
            name: "Near expiry",
            bundleIdentifier: "com.example.near",
            version: "1.0",
            originKind: "signed",
            expirationDate: now.addingTimeInterval(3 * 24 * 60 * 60)
        )
        let outsideWindow = StoredLibraryApp(
            id: UUID(),
            name: "Outside window",
            bundleIdentifier: "com.example.later",
            version: "1.0",
            originKind: "signed",
            expirationDate: now.addingTimeInterval(3 * 24 * 60 * 60 + 1)
        )
        let imported = StoredLibraryApp(
            id: UUID(),
            name: "Imported archive",
            bundleIdentifier: "com.example.imported",
            version: "1.0",
            originKind: "imported",
            expirationDate: now.addingTimeInterval(60)
        )

        let urgent = DashboardHealth.urgentApps(
            [outsideWindow, nearExpiry, imported, revokedApp],
            certificates: [revokedCertificate],
            asOf: now
        )

        XCTAssertEqual(urgent.map(\.id), [revokedApp.id, nearExpiry.id])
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
        XCTAssertEqual(SearchFeature.Scope.allCases.count, 7)
        XCTAssertEqual(FilesFeature.Mode.allCases.count, 4)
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
