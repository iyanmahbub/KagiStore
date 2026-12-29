//
//  KagiStoreWidgets.swift
//  KagiStoreWidgets
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import WidgetKit
import SwiftUI
import KagiStoreKit

/// The widget process cannot load the app's `Theme` — that type lives in
/// the app target, which a widget extension may not link. The few tokens
/// this widget needs are kept here with the same values: the brand
/// default tint (#4A5CF2), the status colors, and the row date format.
private enum WidgetTheme {
    static let accent = Color(red: 74.0 / 255.0, green: 92.0 / 255.0, blue: 242.0 / 255.0)
    static let success = Color.green
    static let warning = Color.orange

    static func shortDate(_ date: Date?) -> String {
        guard let date else { return "\u{2014}" }
        let formatter = DateFormatter()
        if Calendar.current.isDateInToday(date) {
            formatter.dateFormat = "HH:mm"
        } else {
            formatter.dateStyle = .medium
            formatter.timeStyle = .none
        }
        return formatter.string(from: date)
    }
}

/// Home-screen widget: library health at a glance.
@main
struct KagiStoreWidgetsBundle: WidgetBundle {
    var body: some Widget {
        LibraryHealthWidget()
        DownloadsWidget()
        DownloadLiveActivityWidget()
        ExpiryWidget()
    }
}

struct LibraryHealthWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(
            kind: "LibraryHealth",
            provider: LibraryHealthProvider()
        ) { entry in
            LibraryHealthView(entry: entry)
                .containerBackground(for: .widget) {
                    WidgetTheme.accent.opacity(0.1)
                }
        }
        .configurationDisplayName("Library health")
        .description("Shows updates, expiring profiles, and the current queue depth.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct LibraryHealthEntry: TimelineEntry {
    let date: Date
    let updates: Int
    let expiring: Int
    let activeDownloads: Int
}

struct LibraryHealthProvider: TimelineProvider {
    func placeholder(in context: Context) -> LibraryHealthEntry {
        LibraryHealthEntry(date: Date(), updates: 3, expiring: 1, activeDownloads: 2)
    }

    func getSnapshot(
        in context: Context,
        completion: @escaping (LibraryHealthEntry) -> Void
    ) {
        completion(currentEntry())
    }

    func getTimeline(
        in context: Context,
        completion: @escaping (Timeline<LibraryHealthEntry>) -> Void
    ) {
        let entry = currentEntry()
        // Refresh every 30 minutes; the store rewrites the timeline when
        // its data changes anyway.
        let next = Calendar.current.date(byAdding: .minute, value: 30, to: Date()) ?? Date()
        completion(Timeline(entries: [entry], policy: .after(next)))
    }

    private func currentEntry() -> LibraryHealthEntry {
        // The widget process cannot share the app's stores directly; it
        // reads the same JSON the app writes.
        let library = WidgetDataStore().loadLibrarySummary()
        let queue = WidgetDataStore().loadQueueDepth()
        return LibraryHealthEntry(
            date: Date(),
            updates: library.updates,
            expiring: library.expiringSoon,
            activeDownloads: queue)
    }
}

struct LibraryHealthView: View {
    let entry: LibraryHealthEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        switch family {
        case .systemMedium:
            medium
        default:
            small
        }
    }

    private var small: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("KagiStore", systemImage: "sparkles")
                .font(.caption.weight(.semibold))
                .foregroundStyle(WidgetTheme.accent)
            Spacer(minLength: 0)
            stat("Updates", value: entry.updates, color: WidgetTheme.accent)
            stat("Expiring", value: entry.expiring, color: WidgetTheme.warning)
            stat("Downloading", value: entry.activeDownloads, color: WidgetTheme.success)
        }
    }

    private var medium: some View {
        HStack(alignment: .center, spacing: 20) {
            VStack(alignment: .leading, spacing: 4) {
                Label("KagiStore", systemImage: "sparkles")
                    .font(.headline)
                    .foregroundStyle(WidgetTheme.accent)
                Text("Library at \(WidgetTheme.shortDate(entry.date))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            VStack(spacing: 8) {
                stat("Updates", value: entry.updates, color: WidgetTheme.accent)
                stat("Expiring soon", value: entry.expiring, color: WidgetTheme.warning)
                stat("Active downloads", value: entry.activeDownloads, color: WidgetTheme.success)
            }
        }
    }

    private func stat(_ title: String, value: Int, color: Color) -> some View {
        HStack {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Text("\(value)")
                .font(.body.weight(.semibold))
                .foregroundStyle(value == 0 ? .secondary : color)
        }
    }
}

/// Reads the JSON the app persists, shared via the app group container
/// when available and the plain sandbox path otherwise.
struct WidgetDataStore {
    struct LibrarySummary {
        let updates: Int
        let expiringSoon: Int
    }

    func loadLibrarySummary() -> LibrarySummary {
        guard let url = libraryFileURL(),
            let data = try? Data(contentsOf: url),
            let entries = try? JSONDecoder().decode([LibraryEntry].self, from: data)
        else {
            return LibrarySummary(updates: 0, expiringSoon: 0)
        }
        return LibrarySummary(
            updates: entries.filter(\.hasUpdate).count,
            expiringSoon: entries.filter { $0.expiryHealth == .expiringSoon }.count)
    }

    func loadQueueDepth() -> Int {
        guard let url = queueFileURL(),
            let data = try? Data(contentsOf: url),
            let count = try? JSONDecoder().decode(Int.self, from: data)
        else { return 0 }
        return count
    }

    private func libraryFileURL() -> URL? {
        container()?.appendingPathComponent("library.json")
            ?? appSupport()?.appendingPathComponent("KagiStore/library.json")
    }

    private func queueFileURL() -> URL? {
        container()?.appendingPathComponent("queue-depth.json")
            ?? appSupport()?.appendingPathComponent("KagiStore/queue-depth.json")
    }

    private func container() -> URL? {
        guard let groupIdentifier = BrandingConfiguration.applicationGroupIdentifier else {
            return nil
        }
        return FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: groupIdentifier)
    }

    private func appSupport() -> URL? {
        FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first
    }
}
