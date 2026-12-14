// Copyright (c) KagiStore. All rights reserved.

import CoreSigner
import Foundation
import XCTest

final class DEREntitlementEncoderTests: XCTestCase {
    func testEncodesBooleanEntitlementUsingCanonicalDERLengths() throws {
        let encoded = try DEREntitlementEncoder.encode(["b": true])
        XCTAssertEqual(encoded, Data([0x30, 0x08, 0x30, 0x06, 0x0C, 0x01, 0x62, 0x01, 0x01, 0xFF]))
    }

    func testXMLAndDERAreGeneratedFromTheSameResolvedEntitlements() throws {
        let entitlements: [String: Any] = [
            "application-identifier": "TEAM123456.com.example.reader",
            "com.apple.developer.team-identifier": "TEAM123456",
            "get-task-allow": true,
            "keychain-access-groups": ["TEAM123456.com.example.reader"]
        ]
        let encoded = try DEREntitlementEncoder.encodePair(entitlements)
        let xmlValue = try PropertyListSerialization.propertyList(from: encoded.xml, format: nil)
            as? [String: Any]

        XCTAssertEqual(
            xmlValue?["application-identifier"] as? String,
            entitlements["application-identifier"] as? String
        )
        XCTAssertEqual(xmlValue?["com.apple.developer.team-identifier"] as? String, "TEAM123456")
        XCTAssertEqual(xmlValue?["get-task-allow"] as? Bool, true)
        XCTAssertEqual(
            xmlValue?["keychain-access-groups"] as? [String],
            ["TEAM123456.com.example.reader"]
        )
        XCTAssertEqual(encoded.xmlSlot, -5)
        XCTAssertEqual(encoded.derSlot, -7)
        XCTAssertEqual(encoded.der.first, 0x30)
        XCTAssertGreaterThan(encoded.der.count, 2)
    }

    func testDictionaryEncodingIsDeterministicRegardlessOfInsertionOrder() throws {
        let first = try DEREntitlementEncoder.encode(["z": 1, "a": "value"])
        let second = try DEREntitlementEncoder.encode(["a": "value", "z": 1])
        XCTAssertEqual(first, second)
    }

    func testRejectsValuesThatCannotBeRepresentedAsPropertyListEntitlements() {
        XCTAssertThrowsError(try DEREntitlementEncoder.encode(["invalid": URL(fileURLWithPath: "/tmp/file")]))
    }
}
