// Copyright (c) KagiStore. All rights reserved.

import Foundation
import XCTest
@testable import Signing

final class AnisetteReachabilityURLTests: XCTestCase {
    func testUnconfiguredAndLegacyRootSelectionsResolveToDefaultServer() {
        let expected = AnisetteGenerator.defaultServerURL
        XCTAssertEqual(expected.absoluteString, "https://ani.iloader.app")
        let selections: [String?] = [nil, "", "   ", "https://iloader.app", "https://iloader.app/"]
        for selection in selections {
            XCTAssertEqual(AnisetteServerCatalog.reachabilityURL(forSelection: selection), expected)
        }
    }

    func testCustomReachabilityURLPreservesItsPath() {
        let customURL = AnisetteServerCatalog.reachabilityURL(
            forSelection: "https://ani.iloader.app/custom"
        )
        XCTAssertEqual(customURL.path, "/custom")
    }
}
