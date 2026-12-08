// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import SwiftUI

/// Rich update row showing installed/available versions, policy state, and source.
struct UpdateDetailRow: View {
    let entry: AppUpdateTracker.Entry

    private var decisionColor: Color {
        switch entry.decision {
        case .updateAvailable: .accentColor
        case .skipped: .orange
        case .held: .purple
        case .upToDate: .green
        }
    }

    private var decisionTitle: String {
        switch entry.decision {
        case .updateAvailable: "Update available"
        case .skipped: "Skipped"
        case .held: "Held"
        case .upToDate: "Current"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(entry.installed.name)
                    .font(.headline)
                Spacer(minLength: 0)
                Text(decisionTitle)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(decisionColor.opacity(0.15), in: Capsule())
                    .foregroundStyle(decisionColor)
            }
            HStack(spacing: 6) {
                Text(entry.installed.version)
                    .strikethrough(entry.decision == .updateAvailable)
                if let available = entry.available {
                    Image(systemName: "arrow.right")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(available.version)
                        .fontWeight(.semibold)
                }
            }
            .font(.subheadline.monospacedDigit())
            if let sourceName = entry.sourceName {
                Text("From \(sourceName)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let latestRelease = entry.latestRelease {
                Text("Feed refreshed \(latestRelease.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}
