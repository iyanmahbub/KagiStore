// Copyright (c) KagiStore. All rights reserved.

import Signing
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
        let derValue = try decodeDERDictionary(encoded.der)
        XCTAssertEqual(derValue["application-identifier"] as? String, xmlValue?["application-identifier"] as? String)
        XCTAssertEqual(
            derValue["com.apple.developer.team-identifier"] as? String,
            xmlValue?["com.apple.developer.team-identifier"] as? String
        )
        XCTAssertEqual(derValue["get-task-allow"] as? Bool, xmlValue?["get-task-allow"] as? Bool)
        XCTAssertEqual(
            derValue["keychain-access-groups"] as? [String],
            xmlValue?["keychain-access-groups"] as? [String]
        )
    }

    func testDictionaryEncodingIsDeterministicRegardlessOfInsertionOrder() throws {
        let first = try DEREntitlementEncoder.encode(["z": 1, "a": "value"])
        let second = try DEREntitlementEncoder.encode(["a": "value", "z": 1])
        XCTAssertEqual(first, second)
    }

    func testRejectsValuesThatCannotBeRepresentedAsPropertyListEntitlements() {
        XCTAssertThrowsError(try DEREntitlementEncoder.encode(["invalid": URL(fileURLWithPath: "/tmp/file")]))
    }

    private func decodeDERDictionary(_ data: Data) throws -> [String: Any] {
        var cursor = 0
        let root = try readNode(data, cursor: &cursor)
        guard root.tag == 0x30, cursor == data.count else { throw DERTestError.malformed }
        var result: [String: Any] = [:]
        var pairCursor = 0
        while pairCursor < root.content.count {
            let pair = try readNode(root.content, cursor: &pairCursor)
            guard pair.tag == 0x30 else { throw DERTestError.malformed }
            var valueCursor = 0
            let key = try readNode(pair.content, cursor: &valueCursor)
            let value = try readNode(pair.content, cursor: &valueCursor)
            guard key.tag == 0x0C, valueCursor == pair.content.count,
                  let keyString = String(data: key.content, encoding: .utf8) else {
                throw DERTestError.malformed
            }
            result[keyString] = try decodeValue(value)
        }
        return result
    }

    private func decodeValue(_ node: DERNode) throws -> Any {
        switch node.tag {
        case 0x0C:
            guard let value = String(data: node.content, encoding: .utf8) else { throw DERTestError.malformed }
            return value
        case 0x01:
            guard node.content.count == 1 else { throw DERTestError.malformed }
            return node.content.first == 0xFF
        case 0x30:
            var cursor = 0
            var strings: [String] = []
            while cursor < node.content.count {
                let child = try readNode(node.content, cursor: &cursor)
                guard child.tag == 0x0C, let string = String(data: child.content, encoding: .utf8) else {
                    throw DERTestError.malformed
                }
                strings.append(string)
            }
            return strings
        default:
            throw DERTestError.malformed
        }
    }

    private func readNode(_ data: Data, cursor: inout Int) throws -> DERNode {
        guard cursor + 2 <= data.count else { throw DERTestError.malformed }
        let tag = data[cursor]
        cursor += 1
        let initialLength = data[cursor]
        cursor += 1
        let length: Int
        if initialLength & 0x80 == 0 {
            length = Int(initialLength)
        } else {
            let count = Int(initialLength & 0x7F)
            guard count > 0, count <= MemoryLayout<Int>.size, cursor + count <= data.count else {
                throw DERTestError.malformed
            }
            var parsed = 0
            for byte in data[cursor..<(cursor + count)] {
                guard parsed <= (Int.max >> 8) else { throw DERTestError.malformed }
                parsed = (parsed << 8) | Int(byte)
            }
            cursor += count
            length = parsed
        }
        guard length >= 0, length <= data.count - cursor else { throw DERTestError.malformed }
        let content = data.subdata(in: cursor..<(cursor + length))
        cursor += length
        return DERNode(tag: tag, content: content)
    }
}

private struct DERNode {
    let tag: UInt8
    let content: Data
}

private enum DERTestError: Error {
    case malformed
}
