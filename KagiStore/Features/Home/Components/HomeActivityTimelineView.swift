// Copyright (c) KagiStore. All rights reserved.

import KagiStoreNetwork
import Storage
import SwiftUI

/// Recent sanitized app events with a full diagnostic log viewer and share action.
struct HomeActivityTimelineView: View {
    let logger: KagiLogger
    @Bindable var downloads: DownloadManager

    @State private var entries: [ActivityTimelineEntry] = []
    @State private var diagnosticLog = ""
    @State private var showingLogs = false

    private var activeDownloads: [ManagedDownload] {
        downloads.downloads.filter {
            $0.status == .queued || $0.status == .downloading || $0.status == .paused
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                SectionHeader(title: "Activity Timeline", systemImage: "clock.arrow.circlepath")
                Spacer()
                Button("View Logs") { showingLogs = true }
                    .font(.caption.weight(.semibold))
                    .disabled(diagnosticLog.isEmpty)
            }
            if !activeDownloads.isEmpty {
                VStack(spacing: 0) {
                    ForEach(activeDownloads) { download in
                        ActiveDownloadTimelineRow(download: download) {
                            switch download.status {
                            case .paused:
                                downloads.resume(download.id)
                            case .queued, .downloading:
                                downloads.pause(download.id)
                            case .wifiDeferred, .signingOnly, .completed, .failed:
                                break
                            }
                        } onCancel: {
                            downloads.cancel(download.id)
                        }
                        if download.id != activeDownloads.last?.id { Divider() }
                    }
                }
                .padding(.horizontal, 12)
                .crystalSurface(cornerRadius: 16, tint: .blue)
            }
            if entries.isEmpty {
                EmptyStateRow(
                    title: "No recent activity",
                    message: "Certificate checks, renewals, transfers, and source refreshes appear here."
                )
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(entries) { entry in
                        ActivityTimelineRow(entry: entry)
                    }
                }
                .padding(.horizontal, 12)
                .crystalSurface(cornerRadius: 16, tint: AppTheme.accent)
            }
        }
        .padding(.horizontal)
        .task {
            await reload()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(20))
                guard !Task.isCancelled else { return }
                await reload()
            }
        }
        .sheet(isPresented: $showingLogs) {
            NavigationStack {
                ScrollView {
                    Text(diagnosticLog.isEmpty ? "No diagnostic events recorded." : diagnosticLog)
                        .font(.system(.footnote, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                }
                .navigationTitle("Diagnostic Logs")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        ShareLink(item: diagnosticLog) {
                            Label("Share", systemImage: "square.and.arrow.up")
                        }
                        .disabled(diagnosticLog.isEmpty)
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { showingLogs = false }
                    }
                }
            }
            .presentationDetents([.medium, .large])
        }
    }

    @MainActor
    private func reload() async {
        entries = await logger.timelineSnapshot(limit: 12)
        diagnosticLog = await logger.timestampedSnapshot().joined(separator: "\n")
    }
}

private struct ActiveDownloadTimelineRow: View {
    let download: ManagedDownload
    let onTogglePause: () -> Void
    let onCancel: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.down.circle.fill")
                .foregroundStyle(.blue)
            VStack(alignment: .leading, spacing: 4) {
                Text(download.name)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                ProgressView(value: download.progress)
                Text(download.statusLine)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Button(action: onTogglePause) {
                Image(systemName: download.status == .paused ? "play.fill" : "pause.fill")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .accessibilityLabel(download.status == .paused ? "Resume download" : "Pause download")
            Button(role: .destructive, action: onCancel) {
                Image(systemName: "xmark")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .accessibilityLabel("Cancel download")
        }
        .padding(.vertical, 10)
    }
}

private struct ActivityTimelineRow: View {
    let entry: ActivityTimelineEntry

    private var tint: Color {
        switch entry.status {
        case .inProgress: .blue
        case .success: .green
        case .failure: .red
        }
    }

    private var statusTitle: String {
        switch entry.status {
        case .inProgress: "Running"
        case .success: "Done"
        case .failure: "Error"
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: entry.status == .failure ? "xmark.circle.fill" : "circle.fill")
                .font(.caption)
                .foregroundStyle(tint)
                .padding(.top, 4)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(entry.title)
                        .font(.subheadline.weight(.medium))
                    Spacer(minLength: 4)
                    Text(statusTitle)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(tint)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(tint.opacity(0.12), in: Capsule())
                }
                Text(entry.timestamp, style: .relative)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 9)
        .accessibilityElement(children: .combine)
    }
}
