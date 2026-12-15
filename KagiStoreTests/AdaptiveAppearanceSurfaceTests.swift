// Copyright (c) KagiStore. All rights reserved.

import KagiFoundation
import XCTest

final class AdaptiveAppearanceSurfaceTests: XCTestCase {
    func testIncreasedContrastProducesOpaqueSurfaceTokensForBothSchemes() {
        XCTAssertEqual(
            AppearanceSurfaceToken.primarySurface(pureBlack: false, darkMode: false, increasedContrast: true),
            .init(red: 0.96, green: 0.96, blue: 0.98)
        )
        XCTAssertEqual(
            AppearanceSurfaceToken.primarySurface(pureBlack: false, darkMode: true, increasedContrast: true),
            .init(red: 0.10, green: 0.10, blue: 0.12)
        )
    }
}
