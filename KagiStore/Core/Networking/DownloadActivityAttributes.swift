// Copyright (c) KagiStore. All rights reserved.

import ActivityKit
import Foundation

/// Shared payload rendered by download Live Activities.
struct DownloadActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        let progress: Double
        let status: String
    }

    let packageName: String
    let downloadID: String
}
