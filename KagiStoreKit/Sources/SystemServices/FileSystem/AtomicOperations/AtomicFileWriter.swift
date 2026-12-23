//
//  AtomicFileWriter.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Writes files by staging beside the destination and replacing, so
/// readers never observe a half-written file.
public struct AtomicFileWriter: Sendable {
    public init() {}

    public func write(_ data: Data, to destination: URL) throws {
        let manager = FileManager.default
        let parent = destination.deletingLastPathComponent()
        try manager.createDirectory(
            at: parent,
            withIntermediateDirectories: true)
        let staging = parent.appendingPathComponent(
            "." + destination.lastPathComponent + "."
                + UUID().uuidString + ".tmp")
        try data.write(to: staging, options: .atomic)
        do {
            if manager.fileExists(atPath: destination.path) {
                _ = try manager.replaceItemAt(
                    destination,
                    withItemAt: staging)
            } else {
                try manager.moveItem(at: staging, to: destination)
            }
        } catch {
            try? manager.removeItem(at: staging)
            throw error
        }
    }
}
