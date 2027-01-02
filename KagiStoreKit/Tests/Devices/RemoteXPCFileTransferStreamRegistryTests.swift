//
//  RemoteXPCFileTransferStreamRegistryTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
@testable import KagiStoreKit

final class RemoteXPCFileTransferStreamRegistryTests: XCTestCase {
    func testAllocatesMonotonicOddStreamsStartingAfterControlChannels() throws {
        var registry = RemoteXPCFileTransferStreamRegistry()
        let first = try registry.allocate(
            for: .fileTransfer(identifier: 100, byteCount: 1_024))
        let second = try registry.allocate(
            for: .fileTransfer(identifier: 101, byteCount: 2_048))
        XCTAssertEqual(first.streamIdentifier, 5)
        XCTAssertEqual(second.streamIdentifier, 7)
        XCTAssertEqual(registry.streamIdentifier(for: 100), 5)
        XCTAssertEqual(registry.activeCount, 2)
    }

    func testRejectsInvalidAndDuplicateDescriptors() throws {
        var registry = RemoteXPCFileTransferStreamRegistry()
        XCTAssertThrowsError(try registry.allocate(for: .string("not a descriptor")))
        XCTAssertThrowsError(
            try registry.allocate(for: .fileTransfer(identifier: 1, byteCount: 0)))
        _ = try registry.allocate(for: .fileTransfer(identifier: 2, byteCount: 10))
        XCTAssertThrowsError(
            try registry.allocate(for: .fileTransfer(identifier: 2, byteCount: 20)))
    }

    func testCompletionReleasesCorrelationButNeverReusesStreamID() throws {
        var registry = RemoteXPCFileTransferStreamRegistry()
        let first = try registry.allocate(
            for: .fileTransfer(identifier: 8, byteCount: 8_000))
        XCTAssertEqual(try registry.complete(streamIdentifier: first.streamIdentifier), first)
        XCTAssertNil(registry.streamIdentifier(for: 8))
        let second = try registry.allocate(
            for: .fileTransfer(identifier: 8, byteCount: 8_000))
        XCTAssertEqual(second.streamIdentifier, 7)
        XCTAssertThrowsError(try registry.complete(streamIdentifier: first.streamIdentifier))
    }

    func testConcurrentTransferLimitIsEnforced() throws {
        var registry = RemoteXPCFileTransferStreamRegistry()
        for identifier in 0..<RemoteXPCFileTransferStreamRegistry.maximumConcurrentTransfers {
            _ = try registry.allocate(
                for: .fileTransfer(identifier: UInt64(identifier), byteCount: 1))
        }
        XCTAssertThrowsError(
            try registry.allocate(for: .fileTransfer(identifier: 99, byteCount: 1)))
        XCTAssertEqual(registry.activeCount, 16)
    }
}
