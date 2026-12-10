// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import SwiftUI

/// Transfer row with package artwork, byte progress, throughput, ETA, and queue controls.
struct DownloadRow: View {
    let download: ManagedDownload
    var onPause: () -> Void
    var onResume: () -> Void
    var onCancel: () -> Void
    var onDownloadAnyway: () -> Void

    private var statusColor: Color {
        switch download.status {
        case .queued: .secondary
        case .wifiDeferred: .orange
        case .signingOnly: .purple
        case .downloading: .blue
        case .paused: .orange
        case .completed: .green
        case .failed: .red
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                packageIcon
                VStack(alignment: .leading, spacing: 3) {
                    Text(download.name)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                    Text(download.status == .wifiDeferred ? "Waiting for Wi-Fi" : download.fileName)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Text(statusTitle)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(statusColor)
            }

            if download.status == .downloading || download.status == .paused {
                if let progress = download.progress {
                    ProgressView(value: progress)
                        .tint(statusColor)
                } else {
                    ProgressView()
                        .tint(statusColor)
                }
                Text(download.statusLine)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            } else if let message = download.errorMessage {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.red)
            } else if download.status == .completed {
                Text("Saved to \(download.localURL?.lastPathComponent ?? download.fileName)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 12) {
                byteSummary
                Spacer(minLength: 0)
                switch download.status {
                case .downloading:
                    Button("Pause", systemImage: "pause.fill", action: onPause)
                case .paused:
                    Button("Resume", systemImage: "play.fill", action: onResume)
                case .wifiDeferred:
                    Button("Download Anyway on Cellular", action: onDownloadAnyway)
                case .queued:
                    Button("Remove", systemImage: "xmark", role: .destructive, action: onCancel)
                case .signingOnly:
                    EmptyView()
                case .completed:
                    Button("Remove", systemImage: "trash", role: .destructive, action: onCancel)
                case .failed:
                    Button("Retry", systemImage: "arrow.clockwise", action: onResume)
                    Button("Remove", systemImage: "trash", role: .destructive, action: onCancel)
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .labelStyle(.titleAndIcon)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var packageIcon: some View {
        if let iconURL = download.iconURL {
            AsyncImage(url: iconURL) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                Image(systemName: "app.dashed")
                    .foregroundStyle(.secondary)
            }
            .frame(width: 42, height: 42)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        } else {
            Image(systemName: "arrow.down.app")
                .font(.title2)
                .foregroundStyle(.tint)
                .frame(width: 42, height: 42)
                .background(.tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
        }
    }

    private var byteSummary: some View {
        Group {
            if let totalBytes = download.totalBytes, totalBytes > 0 {
                Text("\(formatted(download.bytesReceived)) / \(formatted(totalBytes))")
            } else if download.bytesReceived > 0 {
                Text(formatted(download.bytesReceived))
            }
        }
        .font(.caption2.monospacedDigit())
        .foregroundStyle(.secondary)
    }

    private var statusTitle: String {
        switch download.status {
        case .queued: "Queued"
        case .wifiDeferred: "Wi-Fi queued"
        case .signingOnly: "Signing"
        case .downloading: "Downloading"
        case .paused: "Paused"
        case .completed: "Completed"
        case .failed: "Failed"
        }
    }

    private func formatted(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
