// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import XCTest

final class PreferredImportActionTests: XCTestCase {
    func testFilesURLAndWiFiTransferChoicesPersistAndReload() throws {
        let domain = "PreferredImportActionTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }

        for action in ThemeVisualProfile.PreferredImportAction.allCases {
            action.persist(in: defaults)
            XCTAssertEqual(ThemeVisualProfile.PreferredImportAction.stored(in: defaults), action)
            XCTAssertEqual(
                defaults.string(forKey: ThemeVisualProfile.PreferredImportAction.storageKey),
                action.rawValue
            )
        }
    }

    func testMissingOrUnknownImportActionDefaultsToFiles() throws {
        let domain = "PreferredImportActionFallbackTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }

        XCTAssertEqual(ThemeVisualProfile.PreferredImportAction.stored(in: defaults), .browseFiles)
        defaults.set("removed-action", forKey: ThemeVisualProfile.PreferredImportAction.storageKey)
        XCTAssertEqual(ThemeVisualProfile.PreferredImportAction.stored(in: defaults), .browseFiles)
    }
}
