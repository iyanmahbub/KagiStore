// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import SwiftUI

/// One transfer row with progress, speed, ETA, and lifecycle controls.
struct DownloadRow: View {
    let download: ManagedDownload
    var onPause: () -> Void
    var onResume: () -> Void
    var onCancel: () -> Void

    private var statusColor: Color {
        switch download.status {
        case .queued: .secondary
        case .downloading: .blue
        case .paused: .orange
        case .completed: .green
        case .failed: .red
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(download.name)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                    Text(download.fileName)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Text(download.status.rawValue.capitalized)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(statusColor)
            }

            if download.status == .downloading || download.status == .paused {
                if let progress = download.progress {
                    ProgressView(value: progress)
                        .tint(statusColor)
                } else {
                    ProgressView()
                        .progressViewStyle(.linear)
                }
                if download.status == .downloading {
                    Text(download.statusLine)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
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
                switch download.status {
                case .downloading:
                    Button("Pause", systemImage: "pause.fill", action: onPause)
                case .paused:
                    Button("Resume", systemImage: "play.fill", action: onResume)
                case .queued:
                    Button("Remove", systemImage: "xmark", role: .destructive, action: onCancel)
                case .completed, .failed:
                    Button("Remove", systemImage: "trash", role: .destructive, action: onCancel)
                }
                Spacer(minLength: 0)
                if download.bytesReceived > 0 {
                    Text(ByteCountFormatter.string(fromByteCount: download.bytesReceived, countStyle: .file))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .labelStyle(.titleAndIcon)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .contain)
    }
}
