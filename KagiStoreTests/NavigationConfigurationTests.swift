// Copyright (c) KagiStore. All rights reserved.

import Foundation
import XCTest
@testable import KagiStore

@MainActor
final class NavigationConfigurationTests: XCTestCase {
    func testFreshConfigurationStartsOnHome() throws {
        let router = TabRouter(defaults: try makeDefaults())

        XCTAssertEqual(router.selection, .home)
    }

    func testConfiguredLaunchTabAndSearchDestinationAreRestored() throws {
        let defaults = try makeDefaults()
        defaults.set(AppTab.search.rawValue, forKey: "defaultLaunchTab")

        let router = TabRouter(defaults: defaults)

        XCTAssertEqual(router.selection, .search)
        XCTAssertEqual(Set(router.visibleTabs), Set(TabRouter.primaryTabs))
    }

    func testPinnedTabsLeadAndHiddenSelectionMovesToVisibleDestination() throws {
        let router = TabRouter(defaults: try makeDefaults())
        router.select(.library)
        router.setVisible(false, for: .library)
        router.setPinned(true, for: .certificates)

        XCTAssertNotEqual(router.selection, .library)
        XCTAssertFalse(router.visibleTabs.contains(.library))
        XCTAssertEqual(router.visibleTabs.first, .certificates)
        XCTAssertEqual(router.visibleTabs.last, .search)
    }

    func testHiddenSearchFallsBackToPresentation() throws {
        let router = TabRouter(defaults: try makeDefaults())
        router.setVisible(false, for: .search)

        router.openSearch()

        XCTAssertTrue(router.searchPresented)
        XCTAssertNotEqual(router.selection, .search)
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
        router.setPinned(true, for: .certificates)
        router.setVisible(false, for: .library)
        router.select(.discover)

        XCTAssertEqual(router.visibleTabs.first, .certificates)
        router.resetNavigation()

        XCTAssertEqual(router.selection, .home)
        XCTAssertEqual(router.tabOrder, TabRouter.primaryTabs)
        XCTAssertEqual(router.visibleTabs, TabRouter.primaryTabs)
        XCTAssertTrue(router.hiddenTabs.isEmpty)
        XCTAssertTrue(router.pinnedTabs.isEmpty)
    }

    func testInvalidPersistedConfigurationKeepsHomeReachable() throws {
        let defaults = try makeDefaults()
        defaults.set(TabRouter.primaryTabs.map(\.rawValue).joined(separator: ","), forKey: "hiddenPrimaryTabs")

        let router = TabRouter(defaults: defaults)

        XCTAssertEqual(router.visibleTabs, [.home])
        XCTAssertEqual(router.selection, .home)
    }

    private func makeDefaults() throws -> UserDefaults {
        let suiteName = "KagiStore.NavigationTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }
}
