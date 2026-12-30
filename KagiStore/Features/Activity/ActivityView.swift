//
//  ActivityView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// Activity Center combines the live download/install queue with the
/// bounded, redacted diagnostic log already owned by the environment.
struct ActivityView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @EnvironmentObject private var downloadStore: DownloadStore

    @State private var entries: [StoreLog.Entry] = []
    @State private var searchText = ""
    @State private var selectedLevel: LogLevel = .debug
    @State private var shareItems: [Any]?
    @State private var showingClearConfirmation = false

    private var visibleEntries: [StoreLog.Entry] {
        entries.reversed().filter { entry in
            entry.level >= selectedLevel
                && (searchText.isEmpty
                    || entry.category.localizedCaseInsensitiveContains(searchText)
                    || entry.message.localizedCaseInsensitiveContains(searchText))
        }
    }

    var body: some View {
        AnyView(
            List {
                Section {
                    SearchBarView(text: $searchText, placeholder: "Filter activity")
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }

                Section {
                    if downloadStore.items.isEmpty {
                        ContentUnavailableView(
                            "No recent jobs",
                            systemImage: "arrow.down.circle",
                            description: Text("Downloads and installs will appear here while they run and after they finish."))
                    } else {
                        ForEach(downloadStore.items.reversed()) { item in
                            ActivityJobRow(item: item) { action in
                                switch action {
                                case .cancel: downloadStore.cancel(id: item.id)
                                case .retry: downloadStore.retry(id: item.id)
                                case .pause: downloadStore.pause(id: item.id)
                                case .resume: downloadStore.resume(id: item.id)
                                }
                            }
                        }
                    }
                } header: {
                    HStack {
                        Text("Downloads & installs")
                        Spacer()
                        if downloadStore.activeCount > 0 {
                            Text("\(downloadStore.activeCount) active")
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Section {
                    Picker("Minimum level", selection: $selectedLevel) {
                        Text("Debug and above").tag(LogLevel.debug)
                        Text("Info and above").tag(LogLevel.info)
                        Text("Notices and errors").tag(LogLevel.notice)
                        Text("Errors only").tag(LogLevel.error)
                    }
                    if visibleEntries.isEmpty {
                        ContentUnavailableView(
                            searchText.isEmpty ? "No log entries" : "No matching entries",
                            systemImage: "text.alignleft",
                            description: Text("KagiStore keeps a bounded, redacted diagnostic log on this device."))
                    } else {
                        ForEach(Array(visibleEntries.enumerated()), id: \.offset) { item in
                            LogEntryRow(entry: item.element)
                        }
                    }
                } header: {
                    Text("Diagnostics · \(entries.count) recent entries")
                } footer: {
                    Text("Log entries are redacted before storage. Review any report before sharing it.")
                }
            }
                .listStyle(.insetGrouped)
                .navigationTitle("Activity")
        )
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("Export log", systemImage: "square.and.arrow.up") {
                    shareItems = [environment.log.exportText()]
                }
                Button("Clear log", systemImage: "trash") {
                    showingClearConfirmation = true
                }
                .disabled(entries.isEmpty)
            }
        }
        .onAppear(perform: refreshLog)
        .onChange(of: downloadStore.items) { _, _ in refreshLog() }
        .sheet(
            isPresented: Binding(
                get: { shareItems != nil },
                set: { if !$0 { shareItems = nil } }
            )
        ) {
            if let shareItems {
                ShareSheet(items: shareItems)
            }
        }
        .confirmationDialog("Clear diagnostic log?", isPresented: $showingClearConfirmation) {
            Button("Clear log", role: .destructive) {
                environment.log.reset()
                refreshLog()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes the local log entries. Active jobs are not affected.")
        }
    }

    private func refreshLog() {
        entries = environment.log.snapshot()
    }
}

private struct ActivityJobRow: View {
    enum Action { case pause, resume, retry, cancel }
    let item: DownloadStore.Item
    let action: (Action) -> Void

    private var status: String {
        if let progress = item.installProgress {
            return "\(progress.stage.displayName) · \(Int(progress.fraction * 100))%"
        }
        return switch item.state {
        case .queued: "Queued"
        case .running: "Downloading"
        case .paused: "Paused"
        case .verifying: "Verifying"
        case .finished:
            if item.isInstall {
                switch item.deliveryChannel {
                case .some(.ota): "OTA handoff opened"
                case .some(.export): "Signed IPA exported"
                case .some(.tunnel):
                    item.completionNotice?.hasPrefix("InstallationProxy confirmed") == true
                        ? "Installed on paired device" : "Verify device result"
                case .none: "Verify previous result"
                }
            } else {
                "Finished"
            }
        case .failed(let message): message
        case .cancelled: "Cancelled"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Image(systemName: item.isInstall ? "shippingbox" : "arrow.down.circle")
                    .foregroundStyle(Theme.accent)
                Text(item.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                Spacer()
                Text(status).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            if let progress = item.installProgress {
                ProgressView(value: progress.fraction)
                if let detail = progress.detail {
                    Text(detail)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("activity-progress-detail-\(item.id.uuidString)")
                }
            } else if let fraction = item.state.fraction {
                ProgressView(value: fraction)
            }
            HStack {
                if let rate = item.speed, rate > 0 {
                    Text(ByteCountFormatter.string(fromByteCount: Int64(rate), countStyle: .file) + "/s")
                }
                if let eta = item.eta {
                    Text("· \(Int(eta))s left")
                }
                if case .finished(let url) = item.state {
                    Text(url.lastPathComponent).lineLimit(1)
                }
                Spacer()
                switch item.state {
                case .queued, .running, .paused:
                    if item.isInstall {
                        Button("Cancel", systemImage: "xmark.circle") { action(.cancel) }
                    } else if case .paused = item.state {
                        Button("Resume", systemImage: "play.fill") { action(.resume) }
                        Button("Cancel", systemImage: "xmark.circle") { action(.cancel) }
                    } else {
                        Button("Pause", systemImage: "pause.fill") { action(.pause) }
                        Button("Cancel", systemImage: "xmark.circle") { action(.cancel) }
                    }
                case .failed where item.canRetry:
                    Button("Retry", systemImage: "arrow.clockwise") { action(.retry) }
                case .cancelled where item.canRetry:
                    Button("Retry", systemImage: "arrow.clockwise") { action(.retry) }
                case .failed, .cancelled:
                    EmptyView()
                default:
                    EmptyView()
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            if let completionNotice = item.completionNotice {
                Text(completionNotice)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            if let diagnostic = item.installDiagnostic {
                Text(diagnostic.recovery)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}

private struct LogEntryRow: View {
    let entry: StoreLog.Entry

    private var levelColor: Color {
        switch entry.level {
        case .debug: .secondary
        case .info: Theme.accent
        case .notice: Theme.warning
        case .error: Theme.danger
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(entry.level.label)
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(levelColor)
                Text(entry.category)
                    .font(.caption.weight(.semibold))
                Spacer()
                Text(entry.date, style: .time)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Text(entry.message)
                .font(.caption.monospaced())
                .textSelection(.enabled)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 3)
    }
}
