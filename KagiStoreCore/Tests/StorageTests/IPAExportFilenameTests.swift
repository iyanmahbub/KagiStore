// Copyright (c) KagiStore. All rights reserved.

import Storage
import XCTest

final class IPAExportFilenameTests: XCTestCase {
    func testSanitizesFilesystemSeparatorsNullAndRedundantWhitespace() {
        XCTAssertEqual(IPAExportFilename.make(name: "  My / App:\u{0}  ", version: "  1: / 2  "), "My - App-- 1- - 2.ipa")
    }

    func testEmptyComponentsUseSafeFallbacks() {
        XCTAssertEqual(IPAExportFilename.make(name: " \n ", version: "\t"), "App Unknown.ipa")
    }
}
