//
//  DownloadLiveActivity.swift
//  KagiStoreWidgets
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
@preconcurrency import ActivityKit
import SwiftUI
import WidgetKit
import KagiStoreKit

@available(iOS 16.1, *)
struct DownloadLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DownloadActivityAttributes.self) { context in
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label(
                        context.state.isInstall ? "Installing" : "Downloading",
                        systemImage: context.state.isInstall ? "shippingbox" : "arrow.down.circle"
                    )
                    .font(.caption.weight(.semibold))
                    Spacer()
                    Text(context.state.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text(context.state.title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                if let progress = context.state.progress {
                    ProgressView(value: progress)
                        .tint(.blue)
                }
                if let received = context.state.receivedBytes {
                    HStack {
                        Text(ByteCountFormatter.string(fromByteCount: received, countStyle: .file))
                        Spacer()
                        if let speed = context.state.speedBytesPerSecond, speed > 0 {
                            Text("\(ByteCountFormatter.string(fromByteCount: Int64(speed), countStyle: .file))/s")
                        } else if let total = context.state.totalBytes {
                            Text(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))
                        }
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
            }
            .padding()
            .activityBackgroundTint(.black.opacity(0.8))
            .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: context.state.isInstall ? "shippingbox" : "arrow.down.circle")
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(context.state.progress.map { "\(Int($0 * 100))%" } ?? context.state.detail)
                        .font(.caption.monospacedDigit())
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(context.state.title).lineLimit(1)
                        if let progress = context.state.progress {
                            ProgressView(value: progress).tint(.blue)
                        }
                    }
                }
            } compactLeading: {
                Image(systemName: context.state.isInstall ? "shippingbox" : "arrow.down.circle")
            } compactTrailing: {
                Text(context.state.progress.map { "\(Int($0 * 100))%" } ?? "…")
                    .font(.caption2.monospacedDigit())
            } minimal: {
                Image(systemName: context.state.isInstall ? "shippingbox" : "arrow.down.circle")
            }
            .keylineTint(.blue)
        }
    }
}
