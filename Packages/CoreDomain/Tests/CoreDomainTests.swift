// Copyright (c) KagiStore. All rights reserved.

import Foundation
import XCTest
@testable import CoreDomain

final class CoreDomainTests: XCTestCase {
    func testErrorIncludesRecovery() {
        let error = KagiError.invalidInput("Invalid archive")
        XCTAssertEqual(error.errorDescription, "Invalid archive")
        XCTAssertNotNil(error.recoverySuggestion)
    }

    func testModelRoundTrip() throws {
        let app = AppPackage(name: "Example", bundleIdentifier: "example.app", version: "1")
        let data = try JSONEncoder().encode(app)
        XCTAssertEqual(try JSONDecoder().decode(AppPackage.self, from: data), app)
    }
}
