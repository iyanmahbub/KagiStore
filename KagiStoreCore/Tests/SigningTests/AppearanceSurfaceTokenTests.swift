// Copyright (c) KagiStore. All rights reserved.

import KagiFoundation
import XCTest

final class AppearanceSurfaceTokenTests: XCTestCase {
    func testAccessibilityPreferencesResolveOpaqueLightAndDarkSurfaces() {
        XCTAssertEqual(
            AppearanceSurfaceToken.primarySurface(pureBlack: false, darkMode: false, reduceTransparency: true),
            .init(red: 0.96, green: 0.96, blue: 0.98)
        )
        XCTAssertEqual(
            AppearanceSurfaceToken.primarySurface(pureBlack: false, darkMode: true, increasedContrast: true),
            .init(red: 0.10, green: 0.10, blue: 0.12)
        )
        XCTAssertNil(AppearanceSurfaceToken.primarySurface(pureBlack: false, darkMode: false))
    }

    func testPureBlackTokenAppliesOnlyInDarkMode() {
        XCTAssertEqual(
            AppearanceSurfaceToken.primarySurface(pureBlack: true, darkMode: true),
            .init(red: 0, green: 0, blue: 0)
        )
        XCTAssertNil(AppearanceSurfaceToken.primarySurface(pureBlack: true, darkMode: false))
        XCTAssertNil(AppearanceSurfaceToken.primarySurface(pureBlack: false, darkMode: true))
    }
}
