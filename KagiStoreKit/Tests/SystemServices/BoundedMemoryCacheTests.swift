//
//  BoundedMemoryCacheTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// Cost accounting and least-recently-used eviction.
final class BoundedMemoryCacheTests: XCTestCase {
    func testStoresAndReads() {
        let cache = BoundedMemoryCache<String, Int>(maxCost: 10)
        cache.insert(7, for: "a")
        XCTAssertEqual(cache.value(for: "a"), 7)
        XCTAssertNil(cache.value(for: "missing"))
        XCTAssertEqual(cache.currentCost, 1)
    }

    func testEvictsLeastRecentlyUsedWhenOverBudget() {
        let cache = BoundedMemoryCache<String, Int>(maxCost: 3)
        cache.insert(1, for: "a", cost: 2)
        cache.insert(2, for: "b", cost: 2)  // 4 > 3, evicts a
        XCTAssertNil(cache.value(for: "a"))
        XCTAssertEqual(cache.value(for: "b"), 2)
        XCTAssertEqual(cache.currentCost, 2)
    }

    func testReadingRefreshesRecency() {
        // a and b coexist under the budget; c's insertion evicts the
        // least-recently-used entry (b, after the read refreshed a).
        let cache = BoundedMemoryCache<String, Int>(maxCost: 4)
        cache.insert(1, for: "a", cost: 2)
        cache.insert(2, for: "b", cost: 2)
        _ = cache.value(for: "a")  // a becomes most recent
        cache.insert(3, for: "c", cost: 2)  // evicts b
        XCTAssertEqual(cache.value(for: "a"), 1)
        XCTAssertNil(cache.value(for: "b"))
    }

    func testOversizedItemIsNeverStored() {
        let cache = BoundedMemoryCache<String, Int>(maxCost: 2)
        cache.insert(9, for: "big", cost: 5)
        XCTAssertNil(cache.value(for: "big"))
        XCTAssertEqual(cache.currentCost, 0)
    }

    func testRemoveAllResetsCost() {
        let cache = BoundedMemoryCache<String, Int>(maxCost: 5)
        cache.insert(1, for: "a", cost: 3)
        cache.removeAll()
        XCTAssertEqual(cache.count, 0)
        XCTAssertEqual(cache.currentCost, 0)
    }
}
