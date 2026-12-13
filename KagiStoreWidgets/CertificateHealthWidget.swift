// Copyright (c) KagiStore. All rights reserved.

import KagiFoundation
import SwiftUI
import WidgetKit

struct CertificateHealthWidget: Widget {
    let kind = CertificateHealthSummary.widgetKind

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: CertificateHealthProvider()) { entry in
            CertificateHealthWidgetView(summary: entry.summary)
                .containerBackground(.background, for: .widget)
        }
        .configurationDisplayName("Certificate Health")
        .description("Remaining certificate validity and the latest revocation status.")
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
            Label(statusText, systemImage: statusSymbol)
                .font(.caption2)
                .foregroundStyle(statusColor)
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
            Label(statusText, systemImage: statusSymbol)
                .font(.caption2)
                .foregroundStyle(statusColor)
        }
    }

    private var inlineLabel: String {
        guard let daysRemaining else { return "Certificate status unknown" }
        return "\(daysRemaining) days · \(statusText)"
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
        guard let summary else { return .secondary }
        if daysRemaining == 0 { return .red }
        switch summary.revocationStatus {
        case .valid: return .green
        case .revoked: return .red
        case .unknown, .checkFailed: return .orange
        }
    }
}
