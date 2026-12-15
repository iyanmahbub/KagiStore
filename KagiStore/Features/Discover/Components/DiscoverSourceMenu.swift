// Copyright (c) KagiStore. All rights reserved.

import SwiftUI

struct DiscoverSourceMenu: View {
    let sourceCount: Int
    let healthyCount: Int
    let needsReviewCount: Int
    let isRefreshing: Bool
    let onAdd: () -> Void
    let onPaste: () -> Void
    let onBulkAdd: () -> Void
    let onRefresh: () -> Void

    var body: some View {
        Menu {
            Section {
                Label("\(sourceCount) sources", systemImage: "shippingbox")
                Label("\(healthyCount) healthy", systemImage: "checkmark.shield")
                if needsReviewCount > 0 {
                    Label("\(needsReviewCount) need review", systemImage: "exclamationmark.triangle")
                }
            }
            Section {
                Button("Add a source", systemImage: "plus", action: onAdd)
                Button("Paste source links", systemImage: "doc.on.clipboard", action: onPaste)
                Button("Bulk add sources", systemImage: "square.and.arrow.down", action: onBulkAdd)
                Button("Refresh all sources", systemImage: "arrow.clockwise", action: onRefresh)
                    .disabled(isRefreshing || sourceCount == 0)
            }
        } label: {
            Image(systemName: "antenna.radiowaves.left.and.right")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 36, height: 36)
                .background(.ultraThinMaterial, in: Circle())
                .overlay { Circle().strokeBorder(Color.primary.opacity(0.10), lineWidth: 1) }
                .overlay(alignment: .bottomTrailing) {
                    Text(sourceCount > 99 ? "99+" : "\(sourceCount)")
                        .font(.system(size: 8, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 3)
                        .frame(minWidth: 14, minHeight: 14)
                        .background(.tint, in: Capsule())
                        .overlay { Capsule().strokeBorder(.background, lineWidth: 1.5) }
                        .offset(x: 3, y: 3)
                        .accessibilityHidden(true)
                }
        }
        .accessibilityLabel("Sources, \(sourceCount) configured")
        .accessibilityHint("Add, import, paste, or refresh repository sources")
        .accessibilityIdentifier("discover.sources.menu")
    }
}
