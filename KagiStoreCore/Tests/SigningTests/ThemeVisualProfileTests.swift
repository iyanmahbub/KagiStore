// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import Signing
import XCTest

final class ThemeVisualProfileTests: XCTestCase {
    func testAllSixThemesHaveDistinctStructuralProfilesAndRequiredStyleGroups() {
        let profiles = ThemeVisualProfile.Theme.allCases.map(\.visualProfile)
        XCTAssertEqual(Set(profiles.map(\.cardCornerRadius)).count, 6)
        XCTAssertEqual(Set(profiles.map(\.tileCornerRadius)).count, 6)

        for theme in [ThemeVisualProfile.Theme.storeBlue, .skyMint] {
            XCTAssertEqual(theme.visualProfile.surfaceStyle, .liquidGlass)
        }
        for theme in [ThemeVisualProfile.Theme.berrySunset, .zeus] {
            XCTAssertEqual(theme.visualProfile.surfaceStyle, .editorialSoft)
        }
        for theme in [ThemeVisualProfile.Theme.obsidianFrost, .midnight] {
            XCTAssertEqual(theme.visualProfile.surfaceStyle, .tactileMinimal)
        }
    }

    func testPureBlackResolvesOnlyWhenEnabledInDarkMode() {
        XCTAssertEqual(ThemeVisualProfile.resolvedPrimarySurfaceHex(pureBlack: true, darkMode: true), "#000000")
        XCTAssertNil(ThemeVisualProfile.resolvedPrimarySurfaceHex(pureBlack: true, darkMode: false))
        XCTAssertNil(ThemeVisualProfile.resolvedPrimarySurfaceHex(pureBlack: false, darkMode: true))
    }

    func testToolTileAndPreferredImportActionPersistThroughCodable() throws {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        for style in ThemeVisualProfile.ToolTileArtStyle.allCases {
            XCTAssertEqual(try decoder.decode(type(of: style), from: encoder.encode(style)), style)
        }
        for action in ThemeVisualProfile.PreferredImportAction.allCases {
            XCTAssertEqual(try decoder.decode(type(of: action), from: encoder.encode(action)), action)
        }
    }

    func testDirectIPALinkValidationAcceptsHTTPSAndRejectsOtherSchemes() throws {
        let validator = ShortcutActionCoordinator()
        let allowedURL = try XCTUnwrap(URL(string: "https://example.com/app.ipa"))
        XCTAssertEqual(try validator.validatedIPAURL(allowedURL), allowedURL)
        for value in ["http://example.com/app.ipa", "file:///tmp/app.ipa", "ftp://example.com/app.ipa"] {
            let url = try XCTUnwrap(URL(string: value))
            XCTAssertThrowsError(try validator.validatedIPAURL(url))
        }
    }
}
