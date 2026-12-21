//
//  ArchiveExtractionLimits.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Resource budget for extracting untrusted ZIP members into the app sandbox.
/// Limits are checked against the central directory before a destination is
/// created, then cancellation is checked between members.
public struct ArchiveExtractionLimits: Equatable, Sendable {
    public let maximumEntryCount: Int64
    public let maximumEntryBytes: Int64
    public let maximumTotalBytes: Int64
    public let minimumFreeBytes: Int64

    public init(
        maximumEntryCount: Int64 = 100_000,
        maximumEntryBytes: Int64 = 1_073_741_824,
        maximumTotalBytes: Int64 = 4_294_967_296,
        minimumFreeBytes: Int64 = 67_108_864
    ) {
        self.maximumEntryCount = maximumEntryCount
        self.maximumEntryBytes = maximumEntryBytes
        self.maximumTotalBytes = maximumTotalBytes
        self.minimumFreeBytes = minimumFreeBytes
    }

    /// Conservative defaults for IPA/TIPA imports on iOS devices.
    public static let standard = ArchiveExtractionLimits()
}
