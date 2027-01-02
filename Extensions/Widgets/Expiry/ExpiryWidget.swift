//
//  ExpiryWidget.swift
//  KagiStoreWidgets
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import KagiStoreKit
import SwiftUI
import WidgetKit

/// App expiry on the Home and Lock screens.
///
/// The widget reads the snapshot the app wrote and never signs, refreshes or
/// downloads anything: a widget timeline is rendered by the system, so it can
/// only report. Its one decision is how often to ask for a new timeline — every
/// half hour while something is close to expiring, otherwise every few hours —
/// because a widget that reloads constantly is a battery cost with no new facts.
struct ExpiryEntry: TimelineEntry {
    let date: Date
    let snapshot: ExpirySnapshot?
}

struct ExpiryProvider: TimelineProvider {
    /// How often a timeline is rebuilt when nothing is close to expiring.
    static let relaxedInterval: TimeInterval = 4 * 60 * 60
    /// How often it is rebuilt while an expiry is inside the renewal window.
    static let urgentInterval: TimeInterval = 30 * 60

    func placeholder(in context: Context) -> ExpiryEntry {
        ExpiryEntry(date: Date(), snapshot: nil)
    }

    func getSnapshot(in context: Context, completion: @escaping (ExpiryEntry) -> Void) {
        completion(ExpiryEntry(date: Date(), snapshot: ExpiryWidget.loadSnapshot()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<ExpiryEntry>) -> Void) {
        let now = Date()
        let snapshot = ExpiryWidget.loadSnapshot()
        let entry = ExpiryEntry(date: now, snapshot: snapshot)
        let hasUrgent =
            !(snapshot?.expiringSoon(at: now).isEmpty ?? true)
            || !(snapshot?.expired(at: now).isEmpty ?? true)
        let interval = hasUrgent ? Self.urgentInterval : Self.relaxedInterval
        completion(
            Timeline(entries: [entry], policy: .after(now.addingTimeInterval(interval))))
    }
}

struct ExpiryWidget: Widget {
    static let kind = "AppExpiry"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: ExpiryProvider()) { entry in
            ExpiryWidgetView(entry: entry)
                .containerBackground(for: .widget) {
                    LinearGradient(
                        colors: [Color.black, Color(red: 0.07, green: 0.07, blue: 0.09)],
                        startPoint: .top, endPoint: .bottom)
                }
        }
        .configurationDisplayName("App expiry")
        .description("How long the profiles on your apps last.")
        .supportedFamilies([
            .systemSmall, .systemMedium, .systemLarge,
            .accessoryCircular, .accessoryRectangular, .accessoryInline,
        ])
    }

    /// The snapshot from the app group, or `nil` when the app has not written one.
    ///
    /// `nonisolated` because it only reads a file: the provider asks for it from
    /// a background queue, and the widget type itself is main-actor work.
    nonisolated static func loadSnapshot() -> ExpirySnapshot? {
        guard let container = containerURL() else { return nil }
        return ExpirySnapshotFile.read(
            at: container.appendingPathComponent(ExpirySnapshotFile.name))
    }

    nonisolated private static func containerURL() -> URL? {
        guard let group = BrandingConfiguration.applicationGroupIdentifier else { return nil }
        return FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: group)
    }
}

struct ExpiryWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: ExpiryEntry

    private var now: Date { entry.date }

    var body: some View {
        Group {
            switch family {
            case .accessoryInline:
                Text(inlineText)
            case .accessoryCircular:
                circularBody
            case .accessoryRectangular:
                rectangularBody
            case .systemSmall:
                smallBody
            case .systemMedium, .systemLarge:
                listBody
            default:
                smallBody
            }
        }
        .widgetURL(deepLink)
    }

    private var inlineText: String {
        guard let snapshot = entry.snapshot else { return "KagiStore — no data yet" }
        return snapshot.headline(at: now)
    }

    private var remainingFraction: Double {
        guard let snapshot = entry.snapshot,
            let next = snapshot.soonestFirst.first
        else { return 0 }
        let total = ExpirySnapshot.renewalWindow
        let remaining = next.expiresAt.timeIntervalSince(now)
        return min(1, max(0, remaining / total))
    }

    private var allExpired: Bool {
        guard let snapshot = entry.snapshot else { return false }
        return !snapshot.entries.isEmpty && snapshot.expired(at: now).count == snapshot.entries.count
    }

    private var circularBody: some View {
        Gauge(value: remainingFraction) {
            Image(systemName: "clock")
        } currentValueLabel: {
            Text(shortCountdown)
                .font(.caption2)
        }
        .gaugeStyle(.accessoryCircular)
        .tint(allExpired ? .red : .accentColor)
    }

    private var rectangularBody: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(entry.snapshot?.headline(at: now) ?? "KagiStore")
                .font(.headline)
                .lineLimit(1)
            Text(entry.snapshot?.subtitle(at: now) ?? "Open the app to add sources")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    private var smallBody: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Expiry")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(entry.snapshot?.headline(at: now) ?? "No apps yet")
                .font(.headline)
                .minimumScaleFactor(0.7)
                .lineLimit(2)
            Spacer(minLength: 0)
            Text(entry.snapshot?.subtitle(at: now) ?? "Open KagiStore to sign in")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var listBody: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("App expiry")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(entry.snapshot?.subtitle(at: now) ?? "")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
            if let snapshot = entry.snapshot, !snapshot.entries.isEmpty {
                ForEach(Array(snapshot.soonestFirst.prefix(family == .systemLarge ? 6 : 3)), id: \.id) {
                    item in
                    HStack(spacing: 6) {
                        Image(systemName: "app.badge")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text(item.name)
                            .font(.caption)
                            .lineLimit(1)
                        Spacer()
                        Text(ExpirySnapshot.countdown(until: item.expiresAt, from: now))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(item.expiresAt <= now ? .red : .secondary)
                    }
                }
            } else {
                Text("No signed apps yet. Add a source and install one.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// `3d`, `5h`, `42m`.
    private var shortCountdown: String {
        guard let snapshot = entry.snapshot, let next = snapshot.soonestFirst.first else {
            return "—"
        }
        let remaining = next.expiresAt.timeIntervalSince(now)
        guard remaining > 0 else { return "0" }
        if remaining >= 86_400 { return "\(Int(remaining / 86_400))d" }
        if remaining >= 3_600 { return "\(Int(remaining / 3_600))h" }
        return "\(max(1, Int(remaining / 60)))m"
    }

    /// The row the widget opens: My Apps, so the countdown can be acted on.
    private var deepLink: URL? {
        guard let scheme = BrandingConfiguration.urlScheme else { return nil }
        return URL(string: "\(scheme)://library")
    }
}
