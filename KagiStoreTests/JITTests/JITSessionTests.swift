//
//  JITSessionTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// JIT scripts are Codable identities with a default freshness date.
final class JITSessionTests: XCTestCase {
    func testScriptCodableRoundTrip() throws {
        let script = JITScript(
            bundleIdentifier: "com.example.app",
            name: "main", source: "print(1)")
        let data = try JSONEncoder().encode(script)
        let decoded = try JSONDecoder().decode(JITScript.self, from: data)
        XCTAssertEqual(decoded.id, script.id)
        XCTAssertEqual(decoded.name, "main")
        XCTAssertEqual(decoded.source, "print(1)")
    }
}
