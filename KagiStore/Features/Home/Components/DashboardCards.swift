// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreNetwork
import Storage
import SwiftUI

/// Rounded numeric tile used in the dashboard header row.
struct StatTile: View {
    let title: String
    let value: String
    let symbol: String
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: symbol)
                .font(.headline)
                .foregroundStyle(tint)
            Text(value)
                .font(.title2.bold())
                .contentTransition(.numericText())
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title): \(value)")
    }
}

/// Section title with an SF Symbol used across dashboards.
struct SectionHeader: View {
    let title: String
    let systemImage: String

    var body: some View {
        Label(title, systemImage: systemImage)
            .font(.headline)
            .foregroundStyle(.primary)
    }
}

/// Neutral placeholder row for empty dashboard sections.
struct EmptyStateRow: View {
    let title: String
    let message: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.subheadline.weight(.semibold))
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// Banner summarizing revoked or soon-to-expire certificates.
struct CertificateHealthBanner: View {
    let summary: DashboardHealth

    private var isCritical: Bool { summary.revokedCount > 0 }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: isCritical ? "exclamationmark.octagon.fill" : "clock.badge.exclamationmark")
                .font(.title3)
                .foregroundStyle(isCritical ? .red : .orange)
            VStack(alignment: .leading, spacing: 4) {
                Text(isCritical ? "Revoked certificate detected" : "Certificates expiring soon")
                    .font(.subheadline.weight(.semibold))
                Text(summary.headline)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background((isCritical ? Color.red : Color.orange).opacity(0.12),
                                                                    in: RoundedRectangle(cornerRadius: 14,
                                                                                         style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// Compact row for an app added to the library recently.
struct RecentImportRow: View {
    let app: StoredLibraryApp

    var body: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(.tint.opacity(0.15))
                .frame(width: 40, height: 40)
                .overlay {
                    Image(systemName: app.originKind == "signed" ? "signature" : "shippingbox.fill")
                        .foregroundStyle(.tint)
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(app.name)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                Text("\(app.version) · \(app.originKind.capitalized)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if let expirationDate = app.expirationDate {
                Text(expirationDate, format: .dateTime.month(.abbreviated).day())
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}

/// Row offering an update with a one-tap enqueue action.
struct UpdateRow: View {
    let entry: AppUpdateTracker.Entry
    var enqueue: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.installed.name)
                    .font(.subheadline.weight(.medium))
                Text("\(entry.installed.version) → \(entry.available?.version ?? "—")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button("Update", action: enqueue)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(entry.available?.downloadURL == nil)
        }
        .padding(.vertical, 4)
    }
}
