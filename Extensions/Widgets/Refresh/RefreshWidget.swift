//
//  RefreshWidget.swift
//  KagiStoreWidgets
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import WidgetKit
import SwiftUI
import AppIntents

/// One-tap timeline reload — the widget-side refresh control.
struct RefreshWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(
            kind: "RefreshWidget",
            provider: RefreshTimelineProvider()
        ) { entry in
            RefreshWidgetView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Refresh")
        .description("Reload KagiStore widget data.")
        .supportedFamilies([.systemSmall])
    }
}

/// Reloads every KagiStore timeline; the widgets pick up whatever the
/// app last persisted.
struct ReloadKagiStoreTimelinesIntent: AppIntent {
    static let title: LocalizedStringResource = "Reload KagiStore Widgets"
    static let description = IntentDescription(
        "Asks KagiStore to refresh the data every widget reads.")

    func perform() async throws -> some IntentResult {
        WidgetCenter.shared.reloadAllTimelines()
        return .result()
    }
}

struct RefreshEntry: TimelineEntry {
    let date: Date
    let updates: Int
    let expiringSoon: Int
}

struct RefreshTimelineProvider: TimelineProvider {
    func placeholder(in context: Context) -> RefreshEntry {
        RefreshEntry(date: Date(), updates: 3, expiringSoon: 1)
    }

    func getSnapshot(
        in context: Context,
        completion: @escaping (RefreshEntry) -> Void
    ) {
        let summary = WidgetDataStore().loadLibrarySummary()
        completion(
            RefreshEntry(
                date: Date(), updates: summary.updates,
                expiringSoon: summary.expiringSoon))
    }

    func getTimeline(
        in context: Context,
        completion: @escaping (Timeline<RefreshEntry>) -> Void
    ) {
        let summary = WidgetDataStore().loadLibrarySummary()
        let entry = RefreshEntry(
            date: Date(), updates: summary.updates,
            expiringSoon: summary.expiringSoon)
        completion(Timeline(entries: [entry], policy: .atEnd))
    }
}

struct RefreshWidgetView: View {
    let entry: RefreshEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Updates \(entry.updates) · Expiring \(entry.expiringSoon)")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button(intent: ReloadKagiStoreTimelinesIntent()) {
                Label("Refresh", systemImage: "arrow.clockwise")
                    .font(.subheadline.weight(.semibold))
            }
            .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}
