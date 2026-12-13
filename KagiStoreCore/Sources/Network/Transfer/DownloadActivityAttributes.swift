// Copyright (c) KagiStore. All rights reserved.

#if os(iOS)
import ActivityKit
import Foundation

/// Shared payload rendered by download Live Activities.
public struct DownloadActivityAttributes: ActivityAttributes, Sendable {
    public struct ContentState: Codable, Hashable, Sendable {
        public let progress: Double
        public let status: String

        public init(progress: Double, status: String) {
            self.progress = progress
            self.status = status
        }
    }

    public let packageName: String
    public let downloadID: String

    public init(packageName: String, downloadID: String = UUID().uuidString) {
        self.packageName = packageName
        self.downloadID = downloadID
    }
}
#endif
