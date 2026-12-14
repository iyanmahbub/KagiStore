// Copyright (c) KagiStore. All rights reserved.

import SwiftUI

struct DiscoverCacheStatusView: View {
    let lastSyncedAt: Date?
    let hasRefreshError: Bool
    let isOffline: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: hasRefreshError ? "exclamationmark.arrow.circlepath" : (isOffline ? "wifi.slash" : "checkmark.icloud"))
                .foregroundStyle(hasRefreshError ? Color.orange : Color.secondary)
            Text(statusText)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .accessibilityElement(children: .combine)
    }

    private var statusText: String {
        let timestamp = lastSyncedAt?.formatted(date: .abbreviated, time: .omitted) ?? "Not synced yet"
        let cacheLabel = isOffline ? "Offline cache" : "Cache available"
        if hasRefreshError { return "\(cacheLabel) · Last synced \(timestamp) · Refresh failed" }
        return "\(cacheLabel) · Last synced \(timestamp)"
    }
}
