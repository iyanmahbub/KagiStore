//
//  StoreAppFacts.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// The metrics strip Apple puts under the app's name: four facts, side by side,
/// scrollable when the screen is narrow.
///
/// Every value is a published one — the version being offered, the size the feed
/// declares, whether a SHA-256 was published at all, and how many sources carry
/// this bundle identifier. Nothing is estimated: a fact the feed does not
/// publish reads "Not published" rather than a plausible number.
struct StoreMetricsStrip: View {
    struct Metric: Identifiable, Equatable {
        let label: String
        let value: String
        /// A second line, for the one metric that needs a qualifier.
        var detail: String?
        /// Tints the value when it is a verdict (verified / missing).
        var isWarning = false

        var id: String { label }
    }

    let metrics: [Metric]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 0) {
                ForEach(Array(metrics.enumerated()), id: \.element.id) { index, metric in
                    if index > 0 {
                        Divider()
                            .frame(height: 34)
                            .overlay(Theme.separator)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(LocalizedStringKey(metric.label))
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .textCase(.uppercase)
                            .lineLimit(1)
                        Text(metric.value)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(metric.isWarning ? Theme.warning : .primary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                        if let detail = metric.detail {
                            Text(detail)
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                    }
                    .frame(minWidth: 92, alignment: .leading)
                    .padding(.horizontal, Theme.Spacing.medium)
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(.vertical, 10)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardStyle()
        .accessibilityIdentifier("details.metrics")
    }
}

/// The "App Privacy"-shaped card: what the package actually is, from the
/// inspector that read it, or from the feed when there is no package yet.
///
/// This is a summary of facts, not a promise. Each row says where its value came
/// from — `Inspected` when `IPAInspector` read the retained package, `Feed` when
/// it comes from the source's published metadata — so a claim with no inspection
/// behind it is visibly weaker. Encryption and injected libraries are the
/// inspector's own readings, and LiveContainer compatibility is derived from
/// them (LiveContainer runs unencrypted guest apps) rather than asserted.
struct StoreCapabilitiesCard: View {
    struct Row: Identifiable, Equatable {
        enum Source: String {
            case inspected = "Inspected"
            case feed = "Feed"
            case policy = "Policy"

            var isVerified: Bool { self == .inspected }
        }

        let title: String
        let value: String
        let systemImage: String
        let source: Source
        var isWarning = false

        var id: String { title }
    }

    let rows: [Row]
    /// Shown under the rows when no package has been inspected yet.
    let footnote: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.small) {
            SectionHeader(title: "Capabilities & Safety")
            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    if index > 0 {
                        Divider()
                            .overlay(Theme.separator)
                            .padding(.leading, 44)
                    }
                    rowBody(row)
                }
                if let footnote {
                    Divider()
                        .overlay(Theme.separator)
                        .padding(.leading, 44)
                    Text(footnote)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                }
            }
            .cardStyle()
        }
        .accessibilityIdentifier("details.capabilities")
    }

    private func rowBody(_ row: Row) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: row.systemImage)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(row.isWarning ? Theme.warning : Theme.accent)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(LocalizedStringKey(row.title))
                        .font(.subheadline.weight(.medium))
                    badge(row.source)
                }
                Text(row.value)
                    .font(.caption)
                    .foregroundStyle(row.isWarning ? Theme.warning : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Theme.Spacing.medium)
        .padding(.vertical, Theme.Spacing.small)
        .accessibilityElement(children: .combine)
    }

    private func badge(_ source: Row.Source) -> some View {
        Text(LocalizedStringKey(source.rawValue))
            .font(.system(size: 9, weight: .bold))
            .textCase(.uppercase)
            .foregroundStyle(source.isVerified ? Theme.accent : Color.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                (source.isVerified ? Theme.accentSoft : Color.primary.opacity(0.06)),
                in: Capsule()
            )
    }
}
