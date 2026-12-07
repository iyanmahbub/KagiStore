// Copyright (c) KagiStore. All rights reserved.

import ActivityKit
import Foundation

/// Attributes for the app's download Live Activity.
public struct DownloadActivityAttributes: ActivityAttributes {
    /// Live download status and progress.
    public struct ContentState: Codable, Hashable {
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
