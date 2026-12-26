//
//  OPACKTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// OPACK encoding and decoding, checked against bytes produced by the MIT-licensed
/// Python implementation this port was adapted from (recorded, with its commit and
/// file, in `docs/engineering/sources/source-provenance.md`). Using its output as the
/// fixture is deliberate: the port is supposed to reproduce those bytes exactly, so
/// the fixture is the specification rather than a restatement of my own code.
///
/// **These tests have not been executed.** There is no Swift toolchain in the
/// environment where they were written; they describe what must hold when one runs.
final class OPACKTests: XCTestCase {

    private func hex(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    private func bytes(_ text: String) -> [UInt8] {
        var out: [UInt8] = []
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.index(index, offsetBy: 2)
            out.append(UInt8(text[index..<next], radix: 16)!)
            index = next
        }
        return out
    }

    // MARK: - Encoding

    func testScalarEncodingsMatchTheReferenceBytes() {
        let cases: [(value: OPACK.Value, expected: String)] = [
            (.bool(true), "01"),
            (.bool(false), "02"),
            (.null, "04"),
            (.int(0), "08"),
            (.int(0x27), "2f"),
            (.int(0x28), "3028"),
            (.int(0xff), "30ff"),
            (.int(0x100), "310001"),
            (.int(0xffff), "31ffff"),
            (.int(0x1_0000), "3200000100"),
            (.real(3.5), "360000000000000c40")
        ]
        for entry in cases {
            XCTAssertEqual(hex(OPACK.encode(entry.value)), entry.expected)
        }
    }

    func testStringLengthsCrossTheInlineBoundaryAtThirtyTwo() {
        XCTAssertEqual(hex(OPACK.encode(.string(""))), "40")
        XCTAssertEqual(hex(OPACK.encode(.string("KagiStore"))), "494b61676953746f7265")
        XCTAssertEqual(hex(OPACK.encode(.string(String(repeating: "a", count: 32)))),
                       "60" + String(repeating: "61", count: 32))
        XCTAssertEqual(hex(OPACK.encode(.string(String(repeating: "a", count: 33)))),
                       "6121" + String(repeating: "61", count: 33))
    }

    func testDataCarriesItsOwnInlineRange() {
        XCTAssertEqual(hex(OPACK.encode(.data([1, 2, 3, 4, 5]))), "750102030405")
    }

    func testCollectionsSwitchFromCountedToTerminatedAtFifteen() {
        let three = OPACK.Value.array([OPACK.Value.int(1), OPACK.Value.int(2), OPACK.Value.int(3)])
        XCTAssertEqual(hex(OPACK.encode(three)), "d3090a0b")

        var fourteen: [OPACK.Value] = []
        for number in 0..<14 {
            fourteen.append(OPACK.Value.int(UInt64(number)))
        }
        XCTAssertEqual(hex(OPACK.encode(OPACK.Value.array(fourteen))),
                       "de08090a0b0c0d0e0f101112131415")

        var fifteen = fourteen
        fifteen.append(OPACK.Value.int(14))
        XCTAssertEqual(hex(OPACK.encode(OPACK.Value.array(fifteen))),
                       "df08090a0b0c0d0e0f1011121314151603")
    }

    func testDictionariesAreEncodedInKeyOrderSoTheSameValueIsTheSameBytes() {
        let value = OPACK.Value.dictionary(["a": .int(1), "b": .string("two")])
        XCTAssertEqual(hex(OPACK.encode(value)), "e241610941624374776f")
    }

    func testNestedValuesKeepTheirStructure() {
        let value = OPACK.Value.dictionary([
            "m": .dictionary(["x": .array([.int(1), .bool(true)])])
        ])
        XCTAssertEqual(hex(OPACK.encode(value)), "e1416de14178d20901")
    }

    func testIntegersAreUnsignedSoANegativeCannotBeEncodedAtAll() {
        // The format has no negative form. The reference encoder tests `v <= 0x27`
        // and would have emitted `v + 8` for a negative number — an inline positive
        // value, silently wrong. Here the value type is `UInt64`, so the mistake does
        // not compile instead of becoming a bad message on the wire.
        XCTAssertEqual(OPACK.Value.int(0).intValue, 0)
        XCTAssertNil(OPACK.Value.bool(true).intValue)
    }

    // MARK: - Decoding

    func testDecodingReproducesTheEncodedValue() throws {
        let values: [OPACK.Value] = [
            .bool(false), .null, .int(0x1234), .real(-0.5),
            .string("pair-setup"), .data([0xDE, 0xAD]),
            .array([.int(1), .string("two"), .bool(true)]),
            .dictionary(["name": .string("iPhone"), "model": .string("iPhone")])
        ]
        for value in values {
            XCTAssertEqual(try OPACK.decode(OPACK.encode(value)), value)
        }
    }

    func testBackReferencesAreFollowedForStrings() throws {
        // "abc" is interned, then 0xA0 points at it.
        XCTAssertEqual(try OPACK.decode(bytes("d243616263a0")),
                       .array([.string("abc"), .string("abc")]))
    }

    func testBackReferencesAreFollowedForSizedIntegers() throws {
        // 0x28 is a sized integer, so it is interned; inline integers are not.
        XCTAssertEqual(try OPACK.decode(bytes("d23028a0")), .array([.int(40), .int(40)]))
    }

    func testWideBackReferenceIndicesUseTheirLadder() throws {
        XCTAssertEqual(try OPACK.decode(bytes("d243616263c100")),
                       .array([.string("abc"), .string("abc")]))
    }

    func testADictionaryValueCanBeABackReference() throws {
        let encoded = bytes("e2" + "4161" + "43616263" + "4162" + "a0")
        XCTAssertEqual(try OPACK.decode(encoded),
                       .dictionary(["a": .string("abc"), "b": .string("abc")]))
    }

    func testTruncatedInputIsRefused() {
        XCTAssertThrowsError(try OPACK.decode(bytes("30"))) { error in
            XCTAssertEqual(error as? OPACK.FormatError, .truncated)
        }
    }

    func testTrailingBytesAreRefused() {
        XCTAssertThrowsError(try OPACK.decode(bytes("0101"))) { error in
            XCTAssertEqual(error as? OPACK.FormatError, .trailingBytes(1))
        }
    }

    func testAnUnterminatedCollectionIsRefused() {
        XCTAssertThrowsError(try OPACK.decode(bytes("df0809"))) { error in
            XCTAssertEqual(error as? OPACK.FormatError, .unterminatedCollection)
        }
    }

    func testAnUnknownTagIsRefusedAndNamed() {
        XCTAssertThrowsError(try OPACK.decode(bytes("65"))) { error in
            XCTAssertEqual(error as? OPACK.FormatError, .unsupportedTag(0x65))
        }
    }

    func testABackReferenceBeyondTheTableIsRefused() {
        XCTAssertThrowsError(try OPACK.decode(bytes("d2a0a1"))) { error in
            XCTAssertEqual(
                error as? OPACK.FormatError,
                .backReferenceOutOfRange(index: 0, seen: 0))
        }
    }

    func testANonStringDictionaryKeyIsRefusedRatherThanStringified() {
        // A dictionary whose key is an integer: the reference decoder would invent
        // a stringified key that no counterparty could interpret.
        do {
            _ = try OPACK.decode(bytes("e10901"))
            XCTFail("a dictionary with an integer key must be refused")
        } catch let error as OPACK.FormatError {
            XCTAssertEqual(error, OPACK.FormatError.nonStringDictionaryKey)
        } catch {
            XCTFail("unexpected error type")
        }
    }
}
