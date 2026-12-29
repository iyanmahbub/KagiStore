//
//  OPACKTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import XCTest
@testable import KagiStoreKit

final class OPACKTests: XCTestCase {
    private func hex(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    private func bytes(_ text: String) -> [UInt8] {
        var output: [UInt8] = []
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.index(index, offsetBy: 2)
            output.append(UInt8(text[index..<next], radix: 16)!)
            index = next
        }
        return output
    }

    func testScalarWireValues() {
        let cases: [(OPACK.Value, String)] = [
            (.bool(true), "01"), (.bool(false), "02"), (.null, "04"),
            (.int(0), "08"), (.int(0x27), "2f"), (.int(0x28), "3028"),
            (.int(0xff), "30ff"), (.int(0x100), "310001"),
            (.int(0xffff), "31ffff"), (.int(0x1_0000), "3200000100"),
            (.real(3.5), "360000000000000c40")
        ]
        for (value, expected) in cases {
            XCTAssertEqual(hex(OPACK.encode(value)), expected)
        }
    }

    func testStringLengthEncodingBoundaries() {
        XCTAssertEqual(hex(OPACK.encode(.string(""))), "40")
        XCTAssertEqual(hex(OPACK.encode(.string("KagiStore"))), "494b61676953746f7265")
        XCTAssertEqual(
            hex(OPACK.encode(.string(String(repeating: "a", count: 32)))),
            "60" + String(repeating: "61", count: 32))
        XCTAssertEqual(
            hex(OPACK.encode(.string(String(repeating: "a", count: 33)))),
            "6121" + String(repeating: "61", count: 33))
    }

    func testDataEncoding() {
        XCTAssertEqual(hex(OPACK.encode(.data([1, 2, 3, 4, 5]))), "750102030405")
    }

    func testCollectionLengthBoundaries() {
        XCTAssertEqual(
            hex(OPACK.encode(.array([.int(1), .int(2), .int(3)]))), "d3090a0b")
        let fourteen = (0..<14).map { OPACK.Value.int(UInt64($0)) }
        XCTAssertEqual(
            hex(OPACK.encode(.array(fourteen))),
            "de08090a0b0c0d0e0f101112131415")
        XCTAssertEqual(
            hex(OPACK.encode(.array(fourteen + [.int(14)]))),
            "df08090a0b0c0d0e0f1011121314151603")
    }

    func testDictionaryEncodingIsDeterministic() {
        XCTAssertEqual(
            hex(OPACK.encode(.dictionary(["a": .int(1), "b": .string("two")]))),
            "e241610941624374776f")
    }

    func testNestedValuesRoundTrip() throws {
        let values: [OPACK.Value] = [
            .bool(false), .null, .int(0x1234), .real(-0.5),
            .string("pair-setup"), .data([0xDE, 0xAD]),
            .array([.int(1), .string("two"), .bool(true)]),
            .dictionary(["name": .string("iPhone"), "model": .string("iPhone")]),
            .dictionary(["m": .dictionary(["x": .array([.int(1), .bool(true)])])])
        ]
        for value in values {
            XCTAssertEqual(try OPACK.decode(OPACK.encode(value)), value)
        }
    }

    func testBackReferencesForStringsAndSizedIntegers() throws {
        XCTAssertEqual(
            try OPACK.decode(bytes("d243616263a0")),
            .array([.string("abc"), .string("abc")]))
        XCTAssertEqual(
            try OPACK.decode(bytes("d23028a0")),
            .array([.int(40), .int(40)]))
        XCTAssertEqual(
            try OPACK.decode(bytes("d243616263c100")),
            .array([.string("abc"), .string("abc")]))
    }

    func testDictionaryValuesCanUseBackReferences() throws {
        let encoded = bytes("e2" + "4161" + "43616263" + "4162" + "a0")
        XCTAssertEqual(
            try OPACK.decode(encoded),
            .dictionary(["a": .string("abc"), "b": .string("abc")]))
    }

    func testMalformedInputIsRejected() {
        XCTAssertThrowsError(try OPACK.decode(bytes("30"))) { error in
            XCTAssertEqual(error as? OPACK.FormatError, .truncated)
        }
        XCTAssertThrowsError(try OPACK.decode(bytes("0101"))) { error in
            XCTAssertEqual(error as? OPACK.FormatError, .trailingBytes(1))
        }
        XCTAssertThrowsError(try OPACK.decode(bytes("df0809"))) { error in
            XCTAssertEqual(error as? OPACK.FormatError, .unterminatedCollection)
        }
        XCTAssertThrowsError(try OPACK.decode(bytes("65"))) { error in
            XCTAssertEqual(error as? OPACK.FormatError, .unsupportedTag(0x65))
        }
        XCTAssertThrowsError(try OPACK.decode(bytes("d2a0a1"))) { error in
            XCTAssertEqual(
                error as? OPACK.FormatError,
                .backReferenceOutOfRange(index: 0, seen: 0))
        }
        XCTAssertThrowsError(try OPACK.decode(bytes("e10901"))) { error in
            XCTAssertEqual(error as? OPACK.FormatError, .nonStringDictionaryKey)
        }
    }

    func testDecoderRejectsExcessiveNesting() {
        let nested = [UInt8](repeating: 0xD1, count: 130) + [0x08] +
            [UInt8](repeating: 0x03, count: 130)
        XCTAssertThrowsError(try OPACK.decode(nested)) { error in
            XCTAssertEqual(error as? OPACK.FormatError, .nestingLimitExceeded)
        }
    }
}
