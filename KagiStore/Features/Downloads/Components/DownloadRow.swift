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
                let guidance = InstallErrorMapper.map(rawCode: message)
                VStack(alignment: .leading, spacing: 4) {
                    Text(guidance.reason)
                        .font(.caption)
                        .foregroundStyle(.red)
                    Text(guidance.nextStep)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text("Code: \(guidance.rawCode)")
                        .font(.caption2.monospaced())
                        .foregroundStyle(.tertiary)
                        .textSelection(.enabled)
                }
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
                    Button("Cancel", systemImage: "xmark", role: .destructive, action: onCancel)
                case .paused:
                    Button("Resume", systemImage: "play.fill", action: onResume)
                    Button("Cancel", systemImage: "xmark", role: .destructive, action: onCancel)
                case .wifiDeferred:
                    Button("Download Anyway on Cellular", action: onDownloadAnyway)
                    Button("Cancel", systemImage: "xmark", role: .destructive, action: onCancel)
                case .queued:
                    Button("Cancel", systemImage: "xmark", role: .destructive, action: onCancel)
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
        .padding(12)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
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
            .overlay {
                if isTransferActive { TransferProgressRing(progress: download.progress) }
            }
        } else {
            Image(systemName: "arrow.down.app")
                .font(.title2)
                .foregroundStyle(.tint)
                .frame(width: 42, height: 42)
                .background(.tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
                .overlay {
                    if isTransferActive { TransferProgressRing(progress: download.progress) }
                }
        }
    }

    private var isTransferActive: Bool {
        download.status == .queued || download.status == .downloading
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

/// Small transfer glyph echoing the floating download bubble's arrow and circular progress.
private struct TransferProgressRing: View {
    let progress: Double?

    var body: some View {
        ZStack {
            Circle().stroke(Color.primary.opacity(0.14), lineWidth: 2)
            Circle()
                .trim(from: 0, to: min(1, max(0.035, progress ?? 0.035)))
                .stroke(.tint, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Image(systemName: "arrow.down")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(.tint)
        }
        .padding(2)
        .frame(width: 42, height: 42)
        .accessibilityHidden(true)
    }
}
