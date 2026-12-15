// Copyright (c) KagiStore. All rights reserved.

import KagiFoundation
import SwiftUI
import WidgetKit

private enum CertificateWidgetPalette {
    static let success = Color(.sRGB, red: 48.0 / 255.0, green: 209.0 / 255.0, blue: 88.0 / 255.0, opacity: 1)
    static let info = Color(.sRGB, red: 10.0 / 255.0, green: 132.0 / 255.0, blue: 255.0 / 255.0, opacity: 1)
    static let warning = Color(.sRGB, red: 1, green: 214.0 / 255.0, blue: 10.0 / 255.0, opacity: 1)
    static let error = Color(.sRGB, red: 1, green: 69.0 / 255.0, blue: 58.0 / 255.0, opacity: 1)
}

struct CertificateHealthWidget: Widget {
    let kind = CertificateHealthSummary.widgetKind

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: CertificateHealthProvider()) { entry in
            CertificateHealthWidgetView(summary: entry.summary)
                .containerBackground(.background, for: .widget)
        }
        .configurationDisplayName("Certificate Health")
        .description("OCSP certificate health, certificate expiry, and the earliest-expiring sideloaded app.")
        .supportedFamilies([.systemSmall, .accessoryInline, .accessoryCircular, .accessoryRectangular])
    }
}

private struct CertificateHealthProvider: TimelineProvider {
    func placeholder(in context: Context) -> CertificateHealthEntry {
        CertificateHealthEntry(date: .now, summary: nil)
    }

    func getSnapshot(in context: Context, completion: @escaping (CertificateHealthEntry) -> Void) {
        completion(CertificateHealthEntry(date: .now, summary: loadSummary()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<CertificateHealthEntry>) -> Void) {
        let entry = CertificateHealthEntry(date: .now, summary: loadSummary())
        let nextUpdate = Calendar.current.date(byAdding: .hour, value: 1, to: .now) ?? .now.addingTimeInterval(3_600)
        completion(Timeline(entries: [entry], policy: .after(nextUpdate)))
    }

    private func loadSummary() -> CertificateHealthSummary? {
        let groupIdentifier = (Bundle.main.object(forInfoDictionaryKey: "AppGroupIdentifier") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let groupIdentifier,
              !groupIdentifier.isEmpty,
              !groupIdentifier.contains("$("),
              let defaults = UserDefaults(suiteName: groupIdentifier),
              let data = defaults.data(forKey: CertificateHealthSummary.storageKey) else { return nil }
        return try? JSONDecoder().decode(CertificateHealthSummary.self, from: data)
    }
}

private struct CertificateHealthEntry: TimelineEntry {
    let date: Date
    let summary: CertificateHealthSummary?
}

private struct CertificateHealthWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let summary: CertificateHealthSummary?

    private var daysRemaining: Int? {
        summary?.daysRemaining()
    }

    private var appExpiryText: String? {
        guard let summary, let days = summary.earliestSideloadedAppDaysRemaining() else { return nil }
        return "\(summary.earliestSideloadedAppName ?? "Sideloaded app") · \(days)d"
    }

    private var liveOCSPText: String {
        guard let summary else { return "OCSP · Unknown" }
        let checked = summary.ocspCheckedAt.map { $0.formatted(date: .omitted, time: .shortened) } ?? "not checked"
        return "OCSP · \(summary.revocationStatus.displayTitle) · \(checked)"
    }

    private var statusText: String {
        if daysRemaining == 0 { return "Expired" }
        return summary?.revocationStatus.displayTitle ?? "Unknown"
    }

    var body: some View {
        Group {
            switch family {
            case .accessoryInline:
                Label(inlineLabel, systemImage: "checkmark.seal")
            case .accessoryCircular:
                circularContent
            case .accessoryRectangular:
                rectangularContent
            default:
                smallContent
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var smallContent: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Certificate", systemImage: "checkmark.seal.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(summary?.certificateName ?? "No active certificate")
                .font(.headline)
                .lineLimit(2)
            Spacer(minLength: 0)
            HStack(alignment: .lastTextBaseline) {
                Text(daysRemaining.map(String.init) ?? "—")
                    .font(.system(size: 30, weight: .semibold, design: .rounded))
                Text(daysRemaining == nil ? "days" : "days left")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Label(liveOCSPText, systemImage: statusSymbol)
                .font(.caption2)
                .foregroundStyle(statusColor)
                .lineLimit(1)
            if let appExpiryText {
                Label(appExpiryText, systemImage: "app.badge.clock")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if let pendingUpdateCount = summary?.pendingUpdateCount, pendingUpdateCount > 0 {
                Label("\(pendingUpdateCount) updates", systemImage: "arrow.down.circle.fill")
                    .font(.caption2)
                    .foregroundStyle(CertificateWidgetPalette.info)
                    .lineLimit(1)
            }
        }
        .padding(4)
    }

    private var circularContent: some View {
        VStack(spacing: 2) {
            Text(daysRemaining.map(String.init) ?? "—")
                .font(.system(.title3, design: .rounded).weight(.semibold))
            Text("days")
                .font(.system(.caption2, design: .rounded))
        }
        .foregroundStyle(statusColor)
    }

    private var rectangularContent: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(summary?.certificateName ?? "No active certificate")
                .font(.headline)
                .lineLimit(1)
            Text(daysRemaining.map { "\($0) days remaining" } ?? "Expiry unavailable")
                .font(.caption)
            Label(liveOCSPText, systemImage: statusSymbol)
                .font(.caption2)
                .foregroundStyle(statusColor)
            if let appExpiryText {
                Text(appExpiryText).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            if let pendingUpdateCount = summary?.pendingUpdateCount, pendingUpdateCount > 0 {
                Label("\(pendingUpdateCount) updates pending", systemImage: "arrow.down.circle.fill")
                    .font(.caption2)
                    .foregroundStyle(CertificateWidgetPalette.info)
                    .lineLimit(1)
            }
        }
    }

    private var inlineLabel: String {
        let appStatus = appExpiryText.map { " · \($0)" } ?? ""
        guard let daysRemaining else { return "OCSP \(statusText)\(appStatus)" }
        return "Cert \(daysRemaining)d · OCSP \(statusText)\(appStatus)"
    }

    private var statusSymbol: String {
        guard let summary else { return "questionmark.circle" }
        if daysRemaining == 0 { return "xmark.circle.fill" }
        switch summary.revocationStatus {
        case .valid: return "checkmark.circle.fill"
        case .revoked: return "xmark.circle.fill"
        case .unknown, .checkFailed: return "questionmark.circle"
        }
    }

    private var statusColor: Color {
        guard let summary else { return CertificateWidgetPalette.warning }
        if daysRemaining == 0 { return CertificateWidgetPalette.error }
        switch summary.revocationStatus {
        case .valid: return CertificateWidgetPalette.success
        case .revoked: return CertificateWidgetPalette.error
        case .unknown, .checkFailed: return CertificateWidgetPalette.warning
        }
    }
}
