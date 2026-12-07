// Copyright (c) KagiStore. All rights reserved.

import CoreDomain
import CoreInfrastructure
import Foundation
import XCTest

final class PackageLinkageTests: XCTestCase {
    func testCoreDomainIsLinked() throws {
        let app = AppPackage(name: "Example", bundleIdentifier: "example.app", version: "1")
        let data = try JSONEncoder().encode(app)
        XCTAssertEqual(try JSONDecoder().decode(AppPackage.self, from: data), app)
        XCTAssertEqual(KagiError.invalidInput("Invalid archive").errorDescription, "Invalid archive")
    }

    func testCoreInfrastructureIsLinked() throws {
        let input = ["name": "Example"]
        let data = try PlistCoder.encode(input)
        XCTAssertEqual(try PlistCoder.decode([String: String].self, from: data), input)
    }
}
