//
//  DownloadActivityAttributes.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
#if canImport(ActivityKit) && os(iOS)
    @preconcurrency import ActivityKit
    import Foundation

    /// Shared Live Activity payload for a download or install owned by the app's
    /// single observable DownloadStore / InstallQueue bridge.
    @available(iOS 16.1, *)
    public struct DownloadActivityAttributes: ActivityAttributes {
        public struct ContentState: Codable, Hashable, Sendable {
            public let title: String
            public let detail: String
            public let progress: Double?
            public let receivedBytes: Int64?
            public let totalBytes: Int64?
            public let speedBytesPerSecond: Double?
            public let isInstall: Bool

            public init(
                title: String, detail: String, progress: Double?,
                receivedBytes: Int64? = nil, totalBytes: Int64? = nil,
                speedBytesPerSecond: Double? = nil, isInstall: Bool
            ) {
                self.title = title
                self.detail = detail
                self.progress = progress.map { min(1, max(0, $0)) }
                self.receivedBytes = receivedBytes
                self.totalBytes = totalBytes
                self.speedBytesPerSecond = speedBytesPerSecond
                self.isInstall = isInstall
            }
        }

        public let id: UUID

        public init(id: UUID) { self.id = id }
    }
#endif
