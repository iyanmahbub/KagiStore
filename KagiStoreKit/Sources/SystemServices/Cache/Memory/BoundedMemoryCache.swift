//
//  BoundedMemoryCache.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Cost-bounded in-memory cache with least-recently-used eviction.
public final class BoundedMemoryCache<
    Key: Hashable & Sendable,
    Value: Sendable
>: @unchecked Sendable {
    private struct Entry {
        let value: Value
        let cost: Int
    }

    private let lock = NSLock()
    private let maxCost: Int
    private var storage: [Key: Entry] = [:]
    private var lru: [Key] = []
    private var totalCost = 0

    public init(maxCost: Int) {
        precondition(maxCost > 0, "cache needs a positive cost budget")
        self.maxCost = maxCost
    }

    public var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return storage.count
    }

    public var currentCost: Int {
        lock.lock()
        defer { lock.unlock() }
        return totalCost
    }

    public func value(for key: Key) -> Value? {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = storage[key] else { return nil }
        touch(key)
        return entry.value
    }

    public func insert(_ value: Value, for key: Key, cost: Int = 1) {
        let cost = max(1, cost)
        lock.lock()
        defer { lock.unlock() }
        if let existing = storage[key] {
            totalCost -= existing.cost
            storage[key] = nil
            lru.removeAll { $0 == key }
        }
        // An item larger than the whole budget is never stored.
        guard cost <= maxCost else { return }
        storage[key] = Entry(value: value, cost: cost)
        lru.append(key)
        totalCost += cost
        evictWhileOverBudget()
    }

    public func removeValue(for key: Key) {
        lock.lock()
        defer { lock.unlock() }
        guard let existing = storage[key] else { return }
        totalCost -= existing.cost
        storage[key] = nil
        lru.removeAll { $0 == key }
    }

    public func removeAll() {
        lock.lock()
        defer { lock.unlock() }
        storage.removeAll()
        lru.removeAll()
        totalCost = 0
    }

    private func touch(_ key: Key) {
        lru.removeAll { $0 == key }
        lru.append(key)
    }

    private func evictWhileOverBudget() {
        while totalCost > maxCost, let oldest = lru.first {
            lru.removeFirst()
            if let existing = storage[oldest] {
                totalCost -= existing.cost
                storage[oldest] = nil
            }
        }
    }
}
