// Copyright (c) KagiStore. All rights reserved.

import Foundation
import XCTest
@testable import CoreInfrastructure

final class CoreInfrastructureTests: XCTestCase {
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
}

extension CoreInfrastructureTests {
    func testPlistCoderRoundTrip() throws {
        let input = ["name": "Example"]
        for format in [PropertyListSerialization.PropertyListFormat.xml, .binary] {
            let data = try PlistCoder.encode(input, format: format)
            XCTAssertEqual(try PlistCoder.decode([String: String].self, from: data), input)
        }
    }

    func testArchiveInspectorRejectsTruncatedArchive() {
        XCTAssertThrowsError(try ArchiveInspector.entries(in: Data([0x50, 0x4b, 0x03, 0x04])))
        XCTAssertThrowsError(try ArchiveInspector.entries(in: Data("!<arch>\nshort".utf8)))
    }

    func testArchiveInspectorReadsEmptyZip() throws {
        let emptyZip = Data([0x50, 0x4b, 0x05, 0x06] + Array(repeating: 0, count: 18))
        XCTAssertEqual(try ArchiveInspector.entries(in: emptyZip), [])
    }
}
