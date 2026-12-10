// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Storage
import XCTest
@testable import KagiStoreNetwork

final class GamesCatalogResolverTests: XCTestCase {
    func testCapabilityFiltersAndFreeAccountCompatibility() {
        let package = AppPackage(
            name: "Arcade Emulator",
            bundleIdentifier: "app.example.arcade",
            version: "2.0",
            capabilities: ["Controller Supported", "JIT-Less", "iPad Full-Screen"],
            isFreeAccountCompatible: true,
            category: "Emulator"
        )
        XCTAssertTrue(GamesCatalogResolver.supports(.controllerSupported, package: package))
        XCTAssertTrue(GamesCatalogResolver.supports(.jitLessReady, package: package))
        XCTAssertTrue(GamesCatalogResolver.supports(.iPadFullScreen, package: package))
        XCTAssertTrue(GamesCatalogResolver.supports(.freeAppleIDReady, package: package))
        XCTAssertFalse(GamesCatalogResolver.supports(.jitRecommended, package: package))
    }

    func testResolverFiltersGamesAndDeduplicatesByBundleIdentifier() {
        let sourceOne = UUID()
        let sourceTwo = UUID()
        let gameOne = AppPackage(
            name: "Arcade Quest",
            bundleIdentifier: "app.example.arcade",
            version: "1.0",
            sourceID: sourceOne,
            capabilities: ["controller supported"],
            category: "Games"
        )
        let gameTwo = AppPackage(
            name: "Arcade Quest",
            bundleIdentifier: "app.example.arcade",
            version: "1.1",
            sourceID: sourceTwo,
            capabilities: ["controller supported"],
            category: "Entertainment"
        )
        let app = AppPackage(
            name: "Weather",
            bundleIdentifier: "app.example.weather",
            version: "1.0",
            category: "Utilities"
        )

        let listings = GamesCatalogResolver.resolve(
            packages: [gameOne, gameTwo, app],
            filters: [.controllerSupported]
        )
        XCTAssertEqual(listings.count, 1)
        XCTAssertEqual(listings.first?.bundleIdentifier, "app.example.arcade")
        XCTAssertEqual(listings.first?.sourceCount, 2)
        XCTAssertEqual(listings.first?.apps.count, 2)
    }
}
