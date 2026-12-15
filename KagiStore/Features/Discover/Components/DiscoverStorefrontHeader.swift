// Copyright (c) KagiStore. All rights reserved.

import SwiftUI

struct DiscoverStorefrontHeader: View {
    let updateCount: Int
    let sourceCount: Int
    let healthySourceCount: Int
    let sourcesNeedingReviewCount: Int
    let isRefreshing: Bool
    let onUpdates: () -> Void
    let onSettings: () -> Void
    let onAddSource: () -> Void
    let onPasteSources: () -> Void
    let onBulkAddSources: () -> Void
    let onRefreshSources: () -> Void

    var body: some View {
        ZStack {
            Text("Discover")
                .font(.system(size: 34, weight: .bold, design: .rounded))
                .tracking(-0.9)
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                DiscoverSourceMenu(
                    sourceCount: sourceCount,
                    healthyCount: healthySourceCount,
                    needsReviewCount: sourcesNeedingReviewCount,
                    isRefreshing: isRefreshing,
                    onAdd: onAddSource,
                    onPaste: onPasteSources,
                    onBulkAdd: onBulkAddSources,
                    onRefresh: onRefreshSources
                )
                updatesButton
                ProfileAvatarButton(action: onSettings)
            }
        }
        .frame(height: 44)
        .padding(.horizontal, 20)
        .padding(.top, 8)
    }

    private var updatesButton: some View {
        Button(action: onUpdates) {
            ZStack(alignment: .topTrailing) {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 36, height: 36)
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay { Circle().strokeBorder(Color.primary.opacity(0.10), lineWidth: 1) }
                if updateCount > 0 {
                    Text(updateCount > 99 ? "99+" : "\(updateCount)")
                        .font(.system(size: 9, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, updateCount > 9 ? 4 : 0)
                        .frame(minWidth: 15, minHeight: 15)
                        .background(.red, in: Capsule())
                        .overlay { Capsule().strokeBorder(.background, lineWidth: 1.5) }
                        .offset(x: 3, y: -3)
                        .accessibilityHidden(true)
                }
            }
            .frame(width: 36, height: 36)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(updateCount == 0 ? "Updates" : "Updates, \(updateCount) pending")
        .accessibilityHint("Shows apps with available updates")
        .accessibilityIdentifier("discover.updates")
    }
}
