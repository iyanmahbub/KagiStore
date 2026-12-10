// Copyright (c) KagiStore. All rights reserved.

import Storage
import SwiftUI

/// Visual usage summary with a conservative cache-only cleanup action.
struct HomeStorageSection: View {
    let breakdown: HomeStorageBreakdown
    let isCleaning: Bool
    let onRefresh: () -> Void
    let onFreeSpace: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                SectionHeader(title: "Storage", systemImage: "internaldrive")
                Spacer()
                Text(ByteCountFormatter.string(fromByteCount: breakdown.totalBytes, countStyle: .file))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            VStack(spacing: 11) {
                ForEach(breakdown.items) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(item.category.title)
                                .font(.caption.weight(.medium))
                            Spacer()
                            Text(ByteCountFormatter.string(fromByteCount: item.bytes, countStyle: .file))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        ProgressView(value: Double(item.bytes), total: Double(max(1, breakdown.totalBytes)))
                            .tint(color(for: item.category))
                    }
                }
                HStack {
                    Text("Only temporary cache files are removed. Archives and active downloads are kept.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button {
                        onRefresh()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .accessibilityLabel("Refresh storage usage")
                    Button(action: onFreeSpace) {
                        if isCleaning {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("Free Up Space")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(isCleaning || breakdown.bytes(for: .temporaryCaches) == 0)
                }
            }
            .padding(12)
            .crystalSurface(cornerRadius: 16, tint: AppTheme.accent)
        }
        .padding(.horizontal)
    }

    private func color(for category: HomeStorageCategory) -> Color {
        switch category {
        case .signedArchives: .blue
        case .downloadedArchives: .purple
        case .sandboxContainers: .orange
        case .temporaryCaches: .teal
        }
    }
}
