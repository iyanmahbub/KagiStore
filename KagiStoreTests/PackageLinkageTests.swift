// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreMachO
import Signing
import Storage
import XCTest

final class PackageLinkageTests: XCTestCase {
    func testDomainModelsAreLinked() throws {
        let app = AppPackage(name: "Example", bundleIdentifier: "example.app", version: "1")
        let data = try JSONEncoder().encode(app)
        XCTAssertEqual(try JSONDecoder().decode(AppPackage.self, from: data), app)
        XCTAssertEqual(KagiError.invalidInput("Invalid archive").errorDescription, "Invalid archive")
    }

    func testStorageAndUDIDMatcherAreLinked() throws {
        let input = ["name": "Example"]
        let data = try PlistCoder.encode(input)
        XCTAssertEqual(try PlistCoder.decode([String: String].self, from: data), input)

        let profile: [String: Any] = [
            "ProvisionedDevices": ["00008130-0011223344556677"],
            "Entitlements": ["get-task-allow": true]
        ]
        let match = UDIDMatcher().evaluate(propertyList: profile, deviceUDID: "00008130-0011223344556677")
        XCTAssertTrue(match.isDeviceIncluded)
    }

    func testSigningAndMachOEnginesAreLinked() {
        let slimmer = IPASlimmer()
        let slimOptions = IPASlimmingOptions(stripWatchApps: true, stripUnusedLocalizations: true, cloneSuffix: "2")
        XCTAssertTrue(slimmer.shouldRemoveRelativePath("Watch/App.app/Info.plist", options: slimOptions))
        XCTAssertEqual(
            slimmer.resolveBundleIdentifier(originalBundleIdentifier: "com.example.app", options: slimOptions),
            "com.example.app.clone.2"
        )
        XCTAssertEqual(
            TweakLibraryService.rewriteJailbreakDylibPath(
                "/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate"
            ),
            "@rpath/CydiaSubstrate.framework/CydiaSubstrate"
        )
    }
}
