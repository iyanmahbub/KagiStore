// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import Storage
import SwiftData
import SwiftUI

/// Downloads domain entry point.
public enum DownloadsFeature {
    /// Filter for the transfer queue.
    public enum Filter: String, CaseIterable, Identifiable {
        case active, completed, all

        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .active: "Active"
            case .completed: "Completed"
            case .all: "All"
            }
        }
    }
}

/// Full-screen transfer queue with pause/resume/cancel and speed + ETA reporting.
struct DownloadsView: View {
    let container: AppContainer

    @State private var filter: DownloadsFeature.Filter = .active
    @State private var confirmClearCompleted = false

    private var downloads: [ManagedDownload] {
        switch filter {
        case .active:
            container.downloads.downloads.filter { $0.status != .completed }
        case .completed:
            container.downloads.downloads.filter { $0.status == .completed }
        case .all:
            container.downloads.downloads
        }
    }

    var body: some View {
        List {
            if container.activeWorkCount > 0 {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        if container.downloads.activeCount > 0 {
                            ProgressView(value: container.downloads.aggregateProgress) {
                                Text("Download progress")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        if container.activeSigningOperations > 0 {
                            Label(
                                "Signing \(container.activeSigningOperations) app"
                                    + (container.activeSigningOperations == 1 ? "" : "s"),
                                systemImage: "signature"
                            )
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                        Text("\(container.activeWorkCount) active task\(container.activeWorkCount == 1 ? "" : "s")")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section {
                Picker("Filter", selection: $filter) {
                    ForEach(DownloadsFeature.Filter.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.segmented)
            }

            if downloads.isEmpty {
                Section {
                    if filter == .active, container.activeSigningOperations > 0 {
                        ContentUnavailableView(
                            "Signing in progress",
                            systemImage: "signature",
                            description: Text("The signing sheet shows progress and any required next step.")
                        )
                    } else {
                        ContentUnavailableView(
                            filter == .completed ? "No completed downloads" : "Nothing downloading",
                            systemImage: "arrow.down.circle",
                            description: Text("Downloads started from Discover, Updates, or the Library appear here.")
                        )
                    }
                }
            } else {
                ForEach(downloads) { download in
                    Section {
                        DownloadRow(
                            download: download,
                            onPause: { container.downloads.pause(download.id) },
                            onResume: { container.downloads.resume(download.id) },
                            onCancel: { container.downloads.cancel(download.id) }
                        )
                    }
                }
            }

            if filter != .active && !downloads.isEmpty {
                Section {
                    Button("Clear completed and failed", role: .destructive) {
                        confirmClearCompleted = true
                    }
                }
            }
        }
        .navigationTitle("Downloads")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    container.downloads.resumeInterruptedDownloads()
                } label: {
                    Label("Resume queue", systemImage: "play.circle")
                }
                .disabled(container.downloads.activeCount > 0)
            }
        }
        .confirmationDialog("Remove finished transfers from this list?", isPresented: $confirmClearCompleted) {
            Button("Remove", role: .destructive) {
                for download in container.downloads.downloads
                    where download.status == .completed || download.status == .failed {
                    container.downloads.cancel(download.id)
                }
            }
            Button("Cancel", role: .cancel) {}
        }
    }
}
