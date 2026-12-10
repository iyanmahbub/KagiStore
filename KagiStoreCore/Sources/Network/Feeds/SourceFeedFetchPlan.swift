// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Ordered, normalized feed endpoints used for primary and backup mirror attempts.
public struct SourceFeedFetchPlan: Equatable, Sendable {
    public let endpoints: [URL]

    public init(primaryURL: URL, mirrorURL: URL?) {
        var seen = Set<String>()
        endpoints = [primaryURL, mirrorURL].compactMap { $0 }.filter {
            seen.insert($0.absoluteString).inserted
        }
    }
}
