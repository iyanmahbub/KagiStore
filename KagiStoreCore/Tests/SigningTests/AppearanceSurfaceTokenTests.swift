// Copyright (c) KagiStore. All rights reserved.

import KagiFoundation
import XCTest

final class AppearanceSurfaceTokenTests: XCTestCase {
    func testPureBlackTokenAppliesOnlyInDarkMode() {
        XCTAssertEqual(
            AppearanceSurfaceToken.primarySurface(pureBlack: true, darkMode: true),
            .init(red: 0, green: 0, blue: 0)
        )
        XCTAssertNil(AppearanceSurfaceToken.primarySurface(pureBlack: true, darkMode: false))
        XCTAssertNil(AppearanceSurfaceToken.primarySurface(pureBlack: false, darkMode: true))
    }
}
