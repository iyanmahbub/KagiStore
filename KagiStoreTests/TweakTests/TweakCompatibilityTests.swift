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

    func testCustomPlacementAndPerPayloadPathsRoundTrip() throws {
        let options = InjectionOptions(
            loadPath: .executablePath,
            folder: .custom,
            customRelativePath: "Frameworks/Injected",
            customPathsByPayload: [
                "One.dylib": "Libraries/One",
                "Two.framework": "Frameworks/Private",
            ],
            disabledPayloadNames: ["Disabled.dylib"],
            extensionTargetsByPayload: ["One.dylib": ["Widget.appex"]],
            injectIntoExtensions: true)
        let data = try JSONEncoder().encode(options)
        let decoded = try JSONDecoder().decode(InjectionOptions.self, from: data)
        XCTAssertEqual(decoded, options)
        XCTAssertTrue(InjectionOptions.Folder.allCases.contains(.custom))
    }

    func testLegacyInjectionOptionsDecodeWithoutCustomPathFields() throws {
        let data = Data(
            #"{"loadPath":"@executable_path","folder":"/Frameworks/","injectIntoExtensions":false,"removeLoadCommands":[]}"#.utf8)
        let decoded = try JSONDecoder().decode(InjectionOptions.self, from: data)
        XCTAssertEqual(decoded.folder, .frameworks)
        XCTAssertNil(decoded.customRelativePath)
        XCTAssertNil(decoded.customPathsByPayload)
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
