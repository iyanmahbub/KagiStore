// Copyright (c) KagiStore. All rights reserved.

import ActivityKit
import KagiStoreNetwork
import SwiftUI
import WidgetKit

struct DownloadLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DownloadActivityAttributes.self) { context in
            VStack(alignment: .leading, spacing: 8) {
                Label(context.attributes.packageName, systemImage: "arrow.down.circle.fill")
                    .font(.headline)
                ProgressView(value: context.state.progress)
                Text(context.state.status).font(.caption).foregroundStyle(.secondary)
            }
            .padding()
            .activityBackgroundTint(.black.opacity(0.85))
            .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: "arrow.down.circle.fill")
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(context.attributes.packageName).lineLimit(1)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    ProgressView(value: context.state.progress)
                        .overlay(alignment: .trailing) { Text(context.state.status).font(.caption2) }
                }
            } compactLeading: {
                Image(systemName: "arrow.down.circle.fill")
            } compactTrailing: {
                Text(context.state.progress, format: .percent.precision(.fractionLength(0)))
            } minimal: {
                Image(systemName: "arrow.down.circle.fill")
            }
        }
    }
}
