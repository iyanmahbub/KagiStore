//
//  DownloadsWidget.swift
//  KagiStoreWidgets
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import WidgetKit
import SwiftUI

/// Queue depth at a glance: the count the app persists for widgets,
/// refreshed whenever the timeline reloads.
struct DownloadsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(
            kind: "DownloadsWidget",
            provider: DownloadsTimelineProvider()
        ) { entry in
            DownloadsWidgetView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Downloads")
        .description("Active download and install queue depth.")
        .supportedFamilies([.systemSmall])
    }
}

struct DownloadsEntry: TimelineEntry {
    let date: Date
    let queueDepth: Int
}

struct DownloadsTimelineProvider: TimelineProvider {
    func placeholder(in context: Context) -> DownloadsEntry {
        DownloadsEntry(date: Date(), queueDepth: 2)
    }

    func getSnapshot(
        in context: Context,
        completion: @escaping (DownloadsEntry) -> Void
    ) {
        completion(
            DownloadsEntry(
                date: Date(),
                queueDepth: WidgetDataStore().loadQueueDepth()))
    }

    func getTimeline(
        in context: Context,
        completion: @escaping (Timeline<DownloadsEntry>) -> Void
    ) {
        let entry = DownloadsEntry(
            date: Date(),
            queueDepth: WidgetDataStore().loadQueueDepth())
        completion(
            Timeline(
                entries: [entry],
                policy: .after(
                    Date().addingTimeInterval(15 * 60))))
    }
}

struct DownloadsWidgetView: View {
    let entry: DownloadsEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Downloads", systemImage: "arrow.down.circle")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("\(entry.queueDepth)")
                .font(.system(size: 34, weight: .bold, design: .rounded))
            Text(
                entry.queueDepth == 1
                    ? "item in the queue"
                    : "items in the queue"
            )
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}
