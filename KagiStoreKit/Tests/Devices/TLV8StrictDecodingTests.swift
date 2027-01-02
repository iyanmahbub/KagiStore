//
//  TLV8StrictDecodingTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2027 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

final class TLV8StrictDecodingTests: XCTestCase {
    func testAdjacentShortFieldsRemainDistinct() throws {
        let wire: [UInt8] = [0x06, 0x01, 0x03, 0x06, 0x01, 0x04]
        let decoded = try TLV8.decode(wire)

        XCTAssertEqual(
            decoded,
            [
                TLV8.Item(type: 0x06, value: [0x03]),
                TLV8.Item(type: 0x06, value: [0x04]),
            ])
        XCTAssertNil(TLV8.uniqueValue(of: 0x06, in: decoded))
        XCTAssertEqual(TLV8.values(of: 0x06, in: decoded), [[0x03], [0x04]])
    }

    func testFullWidthFieldFragmentsAreReassembled() throws {
        let first = [UInt8](repeating: 0xA5, count: 255)
        let second = [UInt8](repeating: 0x5A, count: 129)
        var wire: [UInt8] = [0x03, 0xFF]
        wire.append(contentsOf: first)
        wire.append(contentsOf: [0x03, 0x81])
        wire.append(contentsOf: second)

        let decoded = try TLV8.decode(wire)
        XCTAssertEqual(decoded, [TLV8.Item(type: 0x03, value: first + second)])
        XCTAssertEqual(TLV8.uniqueValue(of: 0x03, in: decoded), first + second)
    }

    func testSeparatorEndsAFragmentRun() throws {
        let wire: [UInt8] = [
            0x01, 0x01, 0xAA,
            0xFF, 0x00,
            0x01, 0x01, 0xBB,
        ]
        let decoded = try TLV8.decode(wire)

        XCTAssertEqual(TLV8.values(of: 0x01, in: decoded), [[0xAA], [0xBB]])
        XCTAssertNil(TLV8.uniqueValue(of: 0x01, in: decoded))
    }

    func testUniqueValueRejectsMissingAndDuplicatedFields() throws {
        let empty: [TLV8.Item] = []
        let one = [TLV8.Item(type: 0x04, value: [1, 2])]
        let duplicate = one + [TLV8.Item(type: 0x04, value: [3, 4])]

        XCTAssertNil(TLV8.uniqueValue(of: 0x04, in: empty))
        XCTAssertEqual(TLV8.uniqueValue(of: 0x04, in: one), [1, 2])
        XCTAssertNil(TLV8.uniqueValue(of: 0x04, in: duplicate))
    }
}
