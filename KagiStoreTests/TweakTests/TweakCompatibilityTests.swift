//
//  TweakCompatibilityTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// Injection option shapes are enumerable and Codable — presets and
/// UI depend on both.
final class TweakCompatibilityTests: XCTestCase {
    func testLoadPathsAndFoldersAreEnumerated() {
        XCTAssertFalse(InjectionOptions.LoadPath.allCases.isEmpty)
        XCTAssertFalse(InjectionOptions.Folder.allCases.isEmpty)
    }

    func testLoadPathRawValuesRoundTrip() throws {
        for path in InjectionOptions.LoadPath.allCases {
            let data = try JSONEncoder().encode(path)
            let decoded = try JSONDecoder().decode(
                InjectionOptions.LoadPath.self, from: data)
            XCTAssertEqual(decoded, path)
        }
    }
}
