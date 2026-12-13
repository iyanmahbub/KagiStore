// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import Signing
import XCTest
@testable import Storage

final class StorageUtilitiesTests: XCTestCase {
    func testExtractsEmbeddedXMLPropertyList() throws {
        let plist = try PropertyListSerialization.data(
            fromPropertyList: ["Name": "Development", "Entitlements": ["get-task-allow": true]],
            format: .xml,
            options: 0
        )
        var profile = Data([0x30, 0x82, 0x00, 0x00])
        profile.append(plist)
        profile.append(contentsOf: [0x00, 0xff])

        let result = try MobileProvisionParser.propertyList(from: profile)
        XCTAssertEqual(result["Name"] as? String, "Development")
        XCTAssertEqual((result["Entitlements"] as? [String: Bool])?["get-task-allow"], true)
    }

    func testExtractsPropertyListWithoutXMLDeclaration() throws {
        let profile = Data("prefix<plist version=\"1.0\"><dict><key>Name</key><string>Test</string></dict></plist>suffix".utf8)
        XCTAssertEqual(try MobileProvisionParser.propertyList(from: profile)["Name"] as? String, "Test")
    }

    func testRejectsMissingOrMalformedPropertyList() {
        XCTAssertThrowsError(try MobileProvisionParser.propertyList(from: Data("no plist".utf8)))
        XCTAssertThrowsError(try MobileProvisionParser.propertyList(from: Data("<plist><dict></plist>".utf8)))
        XCTAssertThrowsError(try MobileProvisionParser.propertyList(from: Data("<plist><array/></plist>".utf8)))
    }

    func testPlistCoderRoundTrip() throws {
        let input = ["name": "Example"]
        for format in [PropertyListSerialization.PropertyListFormat.xml, .binary] {
            let data = try PlistCoder.encode(input, format: format)
            XCTAssertEqual(try PlistCoder.decode([String: String].self, from: data), input)
        }
    }

    func testAppConfigurationResolvesInfoDictionaryValues() {
        let configuration = AppConfiguration(info: [
            "CFBundleDisplayName": "KagiStore Dev",
            "CFBundleIdentifier": "com.kagistore.app.dev",
            "CFBundleShortVersionString": "2.0.1",
            "AppEnvironment": "Dev",
            "CFBundleVersion": "42",
            "AppURLScheme": "kagistore-dev",
            "AppGroupIdentifier": "group.com.kagistore.app.dev",
            "SSLCertBaseURL": "https://certs.example.test",
            "AnisetteServerURL": "https://anisette.example.test"
        ])
        XCTAssertEqual(configuration.displayName, "KagiStore Dev")
        XCTAssertEqual(configuration.bundleIdentifier, "com.kagistore.app.dev")
        XCTAssertEqual(configuration.version, "2.0.1")
        XCTAssertEqual(configuration.environmentName, "Dev")
        XCTAssertEqual(configuration.buildNumber, "42")
        XCTAssertEqual(configuration.urlScheme, "kagistore-dev")
        XCTAssertEqual(configuration.appGroupIdentifier, "group.com.kagistore.app.dev")
        XCTAssertEqual(configuration.sslCertificateBaseURL?.absoluteString, "https://certs.example.test")
        XCTAssertEqual(configuration.anisetteServerURL?.absoluteString, "https://anisette.example.test")
    }

    func testAppConfigurationFallsBackToDefaultsForMissingKeys() {
        let configuration = AppConfiguration(info: [:])
        XCTAssertEqual(configuration.urlScheme, "kagistore")
        XCTAssertEqual(configuration.environmentName, "Release")
        XCTAssertNil(configuration.appGroupIdentifier)
    }
}
