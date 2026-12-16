// Copyright (c) KagiStore. All rights reserved.

import Foundation
import XCTest
import KagiStore

@MainActor
final class NavigationConfigurationTests: XCTestCase {
    func testFreshConfigurationStartsOnHome() throws {
        let router = TabRouter(defaults: try makeDefaults())

        XCTAssertEqual(router.selection, .home)
    }

    func testLegacyNavigationPreferencesKeepNewOptionalTabsHidden() throws {
        let defaults = try makeDefaults()
        defaults.set("", forKey: "hiddenPrimaryTabs")

        let router = TabRouter(defaults: defaults)

        XCTAssertEqual(Set(router.visibleTabs), Set(TabRouter.defaultVisible))
        XCTAssertEqual(defaults.integer(forKey: "primaryNavigationSchemaVersion"), 4)
    }

    func testExistingNavigationPreferencesHideNewOptionalTabsDuringMigration() throws {
        let defaults = try makeDefaults()
        defaults.set(1, forKey: "primaryNavigationSchemaVersion")
        defaults.set("", forKey: "hiddenPrimaryTabs")

        let router = TabRouter(defaults: defaults)

        XCTAssertEqual(Set(router.visibleTabs), Set(TabRouter.defaultVisible))
        XCTAssertEqual(defaults.integer(forKey: "primaryNavigationSchemaVersion"), 4)
    }

    func testSearchIsTheFifthNativePrimaryTab() throws {
        let defaults = try makeDefaults()
        defaults.set(AppTab.search.rawValue, forKey: "defaultLaunchTab")

        let router = TabRouter(defaults: defaults)

        XCTAssertEqual(router.selection, .search)
        XCTAssertEqual(router.visibleTabs, [.home, .games, .discover, .library, .search])
        XCTAssertFalse(router.searchPresented)
    }

    func testStorefrontTabsStayVisibleAndOptionalPinnedDestinationsLead() throws {
        let router = TabRouter(defaults: try makeDefaults())
        router.setVisible(true, for: .certificates)
        router.setPinned(true, for: .certificates)
        router.setVisible(false, for: .library)

        XCTAssertTrue(router.visibleTabs.contains(.library))
        XCTAssertEqual(router.visibleTabs.first, .certificates)
        XCTAssertEqual(Array(router.visibleTabs.suffix(5)), TabRouter.defaultVisible)
    }

    func testSearchSelectionUsesTheNativeTabWithoutDetachedPresentation() throws {
        let router = TabRouter(defaults: try makeDefaults())

        router.select(.search)

        XCTAssertFalse(router.searchPresented)
        XCTAssertEqual(router.selection, .search)
    }

    func testUtilityDestinationsOpenTheirFeatureSheetsWithoutReplacingPrimaryTabs() throws {
        let router = TabRouter(defaults: try makeDefaults())

        router.select(.certificates)
        XCTAssertTrue(router.accountPresented)
        XCTAssertTrue(router.accountShowsCertificates)
        XCTAssertEqual(router.selection, .home)

        router.select(.files)
        XCTAssertTrue(router.filesPresented)
        router.select(.sources)
        XCTAssertTrue(router.sourcesPresented)
        router.select(.downloads)
        XCTAssertTrue(router.downloadsPresented)
        router.select(.updates)
        XCTAssertTrue(router.updatesPresented)
    }

    func testContextualSearchKeepsTheSelectedRootAndOffersMatchingScope() throws {
        let router = TabRouter(defaults: try makeDefaults())
        let cases: [(AppTab, SearchFeature.Scope)] = [
            (.discover, .storeApps),
            (.library, .library),
            (.home, .all),
            (.games, .all),
            (.search, .all)
        ]

        for (tab, expectedScope) in cases {
            router.select(tab)
            router.openSearch()

            XCTAssertEqual(router.selection, tab)
            XCTAssertTrue(router.searchPresented)
            XCTAssertEqual(router.searchScope, expectedScope)

            router.dismissSearch()
            XCTAssertEqual(router.selection, tab, "Closing Search must restore the same root tab.")
        }
    }

    func testSearchShortcutToggleOpensThenDismissesWithoutChangingTabs() throws {
        let router = TabRouter(defaults: try makeDefaults())
        router.select(.library)

        router.toggleSearch()
        XCTAssertTrue(router.searchPresented)
        XCTAssertEqual(router.searchScope, .library)
        XCTAssertEqual(router.selection, .library)

        router.toggleSearch()
        XCTAssertFalse(router.searchPresented)
        XCTAssertEqual(router.selection, .library)
    }

    func testImportRequestSelectsLibraryAndIsConsumedOnce() throws {
        let router = TabRouter(defaults: try makeDefaults())
        router.setVisible(false, for: .library)

        router.requestLibraryImport()

        XCTAssertEqual(router.selection, .library)
        XCTAssertTrue(router.visibleTabs.contains(.library))
        XCTAssertTrue(router.consumeLibraryImportRequest())
        XCTAssertFalse(router.consumeLibraryImportRequest())
    }

    func testTabsCanBeReorderedAndResetToHomeDefaults() throws {
        let router = TabRouter(defaults: try makeDefaults())
        router.move(.discover, by: 1)
        router.setVisible(true, for: .certificates)
        router.setPinned(true, for: .certificates)
        router.setVisible(false, for: .library)
        router.select(.discover)

        XCTAssertEqual(router.visibleTabs.first, .certificates)
        router.resetNavigation()

        XCTAssertEqual(router.selection, .home)
        XCTAssertEqual(router.tabOrder, TabRouter.primaryTabs)
        XCTAssertEqual(router.visibleTabs, TabRouter.defaultVisible)
        XCTAssertEqual(router.hiddenTabs, Set(TabRouter.primaryTabs).subtracting(TabRouter.defaultVisible))
        XCTAssertTrue(router.pinnedTabs.isEmpty)
    }

    func testOptionalTabsCanBeShownAndSearchCanBeDragReordered() throws {
        let defaults = try makeDefaults()
        let router = TabRouter(defaults: defaults)

        XCTAssertFalse(router.visibleTabs.contains(.studio))
        XCTAssertFalse(router.visibleTabs.contains(.updates))
        router.setVisible(true, for: .studio)
        router.setVisible(true, for: .updates)
        router.move(fromOffsets: IndexSet(integer: 4), toOffset: 1)

        XCTAssertEqual(router.tabOrder[1], .search)
        XCTAssertTrue(router.visibleTabs.contains(.studio))
        XCTAssertTrue(router.visibleTabs.contains(.updates))

        let restored = TabRouter(defaults: defaults)
        XCTAssertEqual(restored.tabOrder, router.tabOrder)
        XCTAssertTrue(restored.visibleTabs.contains(.studio))
        XCTAssertTrue(restored.visibleTabs.contains(.updates))
    }

    func testSettingsSearchIndexCoversEveryGroupAndNestedControls() throws {
        XCTAssertEqual(SettingsGroup.allCases.count, 5)
        XCTAssertTrue(
            SettingsSearchIndex.search("anisette verify save", group: .coreConnectivity)
                .contains(where: { $0.id == "core.anisette" })
        )
        XCTAssertTrue(
            SettingsSearchIndex.search("drag reorder studio", group: .generalAppearance)
                .contains(where: { $0.id == "general.tabs" })
        )
        XCTAssertTrue(
            SettingsSearchIndex.search("encrypted backup restore", group: .storageBackupsAbout)
                .contains(where: { $0.id == "backup.vault" })
        )
        XCTAssertTrue(
            SettingsSearchIndex.search("OCSP frequency", group: .coreConnectivity)
                .contains(where: { $0.id == "core.signing-policies" })
        )
        XCTAssertTrue(
            SettingsSearchIndex.search("privacy-safe markdown export", group: .storageBackupsAbout)
                .contains(where: { $0.id == "diagnostics.export" })
        )
        XCTAssertTrue(
            SettingsSearchIndex.search("reset preferences", group: .storageBackupsAbout)
                .contains(where: { $0.id == "about.reset" })
        )
        XCTAssertTrue(
            SettingsSearchIndex.search("delete after installing", group: .notificationsAutomation)
                .contains(where: { $0.id == "automation.signing-rules" })
        )
    }

    func testInvalidPersistedConfigurationKeepsHomeReachable() throws {
        let defaults = try makeDefaults()
        defaults.set(TabRouter.primaryTabs.map(\.rawValue).joined(separator: ","), forKey: "hiddenPrimaryTabs")

        let router = TabRouter(defaults: defaults)

        XCTAssertEqual(router.visibleTabs, TabRouter.defaultVisible)
        XCTAssertEqual(router.selection, .home)
    }

    private func makeDefaults() throws -> UserDefaults {
        let suiteName = "KagiStore.NavigationTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }
}
