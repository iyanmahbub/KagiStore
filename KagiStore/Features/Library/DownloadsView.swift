//
//  DownloadsView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import UIKit
import KagiStoreKit

/// The download and install queue.
struct DownloadsView: View {
    @EnvironmentObject private var downloadStore: DownloadStore
    @EnvironmentObject private var environment: AppEnvironment
    @Environment(\.dismiss) private var dismiss

    @State private var showLinkQR = false

    var body: some View {
        ZStack {
            screenBackground()
            VStack(spacing: 12) {
                HStack {
                    Text("Downloads")
                        .font(.headline)
                    Spacer()
                    Button("Clear") {
                        downloadStore.clearFinished()
                    }
                    Button("Done") {
                        dismiss()
                    }
                }
                .padding(.horizontal)
                .padding(.top, 8)

                if let notice = downloadStore.installQueueNotice {
                    Label(notice, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(Theme.warning)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                        .cardStyle()
                        .padding(.horizontal)
                }
                if let link = environment.lastInstallLink {
                    installLinkCard(link)
                }
                if downloadStore.items.isEmpty {
                    EmptyStateView(
                        icon: "arrow.down.circle",
                        title: "No downloads",
                        message:
                            "Packages you fetch from Store and installs you start appear here with progress, pause, and cancel controls.")
                } else {
                    ScrollView {
                        LazyVStack(spacing: 10) {
                            ForEach(downloadStore.items) { item in
                                DownloadRow(item: item) { action in
                                    handle(action, for: item)
                                }
                            }
                        }
                        .padding()
                    }
                }
            }
        }
    }

    /// Copy-and-scan fallback for the most recent over-the-air install
    /// link: the handoff to the browser may not have landed, so the link
    /// stays visible until something newer replaces it.
    private func installLinkCard(_ link: URL) -> some View {
        HStack(alignment: .top, spacing: 12) {
            if showLinkQR {
                QRCodeImage(text: link.absoluteString, side: 92)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text("Last install link")
                    .font(.subheadline.weight(.semibold))
                Text(link.absoluteString)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)
            Button {
                UIPasteboard.general.string = link.absoluteString
            } label: {
                Image(systemName: "doc.on.doc")
            }
            .buttonStyle(.bordered)
            .accessibilityLabel("Copy link")
            Button {
                showLinkQR.toggle()
            } label: {
                Image(systemName: showLinkQR ? "xmark" : "qrcode")
            }
            .buttonStyle(.bordered)
            .accessibilityLabel(showLinkQR ? "Hide QR code" : "Show QR code")
        }
        .font(.subheadline)
        .cardStyle()
        .padding(.horizontal)
        .padding(.top, 8)
    }

    enum RowAction {
        case pause, resume, retry, cancel
    }

    private func handle(_ action: RowAction, for item: DownloadStore.Item) {
        switch action {
        case .pause: downloadStore.pause(id: item.id)
        case .resume: downloadStore.resume(id: item.id)
        case .retry: downloadStore.retry(id: item.id)
        case .cancel: downloadStore.cancel(id: item.id)
        }
    }
}

private struct DownloadRow: View {
    let item: DownloadStore.Item
    let onAction: (DownloadsView.RowAction) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: item.isInstall ? "shippingbox" : "arrow.down.circle")
                    .foregroundStyle(Theme.accent)
                Text(item.title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                Spacer()
                statusPill
            }

            if let progress = item.installProgress {
                StageProgressBar(progress: progress)
            } else {
                switch item.state {
                case .running(let received, let total):
                    ProgressView(value: fraction(received: received, total: total))
                        .tint(Theme.accent)
                    HStack {
                        Text(Theme.byteCount(received))
                        Spacer()
                        if let speed = item.speed, speed > 0 {
                            Text("\(Theme.byteCount(Int64(speed)))/s")
                        }
                        if let eta = item.eta {
                            Text("\(format(eta: eta)) left")
                        } else if let total {
                            Text(Theme.byteCount(total))
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                case .paused(let received, let total):
                    ProgressView(value: fraction(received: received, total: total))
                        .tint(Theme.warning)
                    Text("Paused at \(Theme.byteCount(received))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                case .failed(let message):
                    VStack(alignment: .leading, spacing: 3) {
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(Theme.danger)
                        if let guidance = InstallFailureExplainer.guidance(for: message) {
                            Text(guidance)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                case .verifying:
                    Text("Verifying checksum…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                case .queued, .finished, .cancelled:
                    EmptyView()
                }
            }

            if controlsVisible {
                HStack {
                    Spacer()
                    if !item.isInstall {
                        switch item.state {
                        case .running:
                            Button("Pause") { onAction(.pause) }
                                .buttonStyle(.bordered)
                        case .paused:
                            Button("Resume") { onAction(.resume) }
                                .buttonStyle(.borderedProminent)
                                .tint(Theme.accent)
                        default:
                            EmptyView()
                        }
                    }
                    if item.canRetry {
                        Button("Retry", systemImage: "arrow.clockwise") { onAction(.retry) }
                            .buttonStyle(.borderedProminent)
                            .tint(Theme.accent)
                    }
                    if isActive {
                        Button("Cancel", role: .destructive) { onAction(.cancel) }
                            .buttonStyle(.bordered)
                    }
                }
                .font(.subheadline)
            }
        }
        .cardStyle()
    }

    private var isActive: Bool {
        item.state.isActive
    }

    private var controlsVisible: Bool {
        switch item.state {
        case .running, .paused:
            return true
        default:
            return item.canRetry || (item.isInstall && isActive)
        }
    }

    /// Short human form for the remaining time: "1:05", "4:12", "1:02:03".
    private func format(eta: TimeInterval) -> String {
        let seconds = max(0, Int(eta.rounded()))
        if seconds >= 3600 {
            return String(
                format: "%d:%02d:%02d", seconds / 3600,
                (seconds % 3600) / 60, seconds % 60)
        }
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    private func fraction(received: Int64, total: Int64?) -> Double? {
        guard let total, total > 0 else { return nil }
        return Double(received) / Double(total)
    }

    @ViewBuilder
    private var statusPill: some View {
        switch item.state {
        case .queued:
            StatusPill(text: "queued", color: .secondary)
        case .running:
            StatusPill(text: "downloading", color: Theme.accent)
        case .paused:
            StatusPill(text: "paused", color: Theme.warning)
        case .verifying:
            StatusPill(text: "verifying", color: Theme.accent)
        case .finished:
            StatusPill(text: "done", color: Theme.success)
        case .failed:
            StatusPill(text: "failed", color: Theme.danger)
        case .cancelled:
            StatusPill(text: "cancelled", color: .secondary)
        }
    }
}
