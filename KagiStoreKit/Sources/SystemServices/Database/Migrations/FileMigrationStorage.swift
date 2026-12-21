//
//  FileMigrationStorage.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

public extension MigrationRunner {
    /// File-backed storage for applied migration versions.
    ///
    /// The set lives as JSON next to whatever the migrations touch, so
    /// a relaunch reads what already ran instead of re-running it.
    /// Writes go through `AtomicFileWriter`: readers never observe a
    /// half-written ledger.
    final class FileMigrationStorage: MigrationStorage,
        @unchecked Sendable
    {
        private let lock = NSLock()
        private let fileURL: URL
        private var applied: Set<Int>

        public init(fileURL: URL) {
            self.fileURL = fileURL
            if let data = try? Data(contentsOf: fileURL),
                let versions = try? JSONDecoder().decode(
                    Set<Int>.self,
                    from: data)
            {
                applied = versions
            } else {
                applied = []
            }
        }

        public func appliedVersions() throws -> Set<Int> {
            lock.lock()
            defer { lock.unlock() }
            return applied
        }

        public func markApplied(version: Int) throws {
            lock.lock()
            defer { lock.unlock() }
            applied.insert(version)
            let data = try JSONEncoder().encode(applied)
            try AtomicFileWriter().write(data, to: fileURL)
        }
    }
}
