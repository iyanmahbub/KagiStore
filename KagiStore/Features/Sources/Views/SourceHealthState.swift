// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Storage
import SwiftUI

/// A local trust and freshness signal derived from the source's last successful feed refresh.
enum SourceHealthState: Equatable {
    case current
    case stale
    case unverified
    case offline
    case insecure

    init(source: StoredRepoSource, now: Date = .now) {
        guard source.url.scheme?.lowercased() == "https", source.url.host != nil else {
            self = .insecure
            return
        }
        if source.lastRefreshFailed == true {
            self = .offline
            return
        }
        guard source.lastRefreshedAt != .distantPast else {
            self = .unverified
            return
        }
        self = now.timeIntervalSince(source.lastRefreshedAt) > 7 * 24 * 60 * 60 ? .stale : .current
    }

    var title: String {
        switch self {
        case .current: "Healthy"
        case .stale: "Stale"
        case .unverified: "Not checked"
        case .offline: "Offline / Error"
        case .insecure: "Review URL"
        }
    }

    var detail: String {
        switch self {
        case .current: "Recent successful refresh"
        case .stale: "Last successful refresh was over seven days ago"
        case .unverified: "No successful refresh recorded yet"
        case .offline: "The most recent refresh failed"
        case .insecure: "Use an HTTPS source URL when possible"
        }
    }

    var symbol: String {
        switch self {
        case .current: "checkmark.shield.fill"
        case .stale: "clock.badge.exclamationmark"
        case .unverified: "questionmark.circle"
        case .offline: "wifi.slash"
        case .insecure: "exclamationmark.triangle.fill"
        }
    }

    var tint: Color {
        switch self {
        case .current: .green
        case .stale, .unverified: .orange
        case .offline, .insecure: .red
        }
    }
}
